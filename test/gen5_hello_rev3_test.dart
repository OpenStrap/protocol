// GET_HELLO revision 3: the revision-1 body plus the data-lock flag at 103 and
// the certificate seconds at 107. Synthetic bodies; the offsets are documented
// by two independent projects (OpenHoop docs/provenance.md, NOOP
// docs/PROTOCOL_TRANSPORT.md).

import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

Uint8List body({
  int revision = 3,
  int length = 111,
  int flags = 0,
  int cert = 0,
  int optical = 82,
}) {
  final b = Uint8List(length);
  final v = ByteData.sublistView(b);
  b[0] = revision;
  v.setUint32(1, 810, Endian.little);
  v.setUint32(87, optical, Endian.little);
  b.setAll(91, [50, 43, 1, 0]);
  b[103] = flags;
  if (length >= 111) v.setUint32(107, cert, Endian.little);
  return b;
}

void main() {
  test('an unlocked band gives its certificate time left', () {
    final h = Gen5HelloInfo.parse(body(cert: 1234567))!;
    expect(h.dataLocked, isFalse);
    expect(h.certSecondsLeft, 1234567);
    expect(h.firmwareVersion, '50.43.1.0');
    expect(h.batteryPct, 81.0);
  });

  test('a locked band says so, with nothing left', () {
    final h = Gen5HelloInfo.parse(body(flags: 0x40))!;
    expect(h.dataLocked, isTrue);
    expect(h.certSecondsLeft, 0);
  });

  test('a lock state that is not set up is unknown, whatever bit 0x40 says',
      () {
    expect(Gen5HelloInfo.parse(body(flags: 0x80))!.dataLocked, isNull);
    expect(Gen5HelloInfo.parse(body(flags: 0xC0))!.dataLocked, isNull);
  });

  test('the other status bits are not the lock', () {
    expect(Gen5HelloInfo.parse(body(flags: 0x30))!.dataLocked, isFalse);
  });

  test('the lock flags are not reported as an error byte', () {
    final h = Gen5HelloInfo.parse(body(flags: 0xC0))!;
    expect(h.errorByte, isNull);
    expect(h.lockFlags, 0xC0);
  });

  test('a full revision-3 body identifies the MG, a short one does not', () {
    expect(Gen5HelloInfo.parse(body(optical: 0))!.isMaverick, isTrue);
    expect(Gen5HelloInfo.parse(body(optical: 82))!.isMaverick, isFalse);
    expect(Gen5HelloInfo.parse(body(optical: 0, length: 110))!.isMaverick,
        isFalse);
  });

  test('the response frame holds the certificate with no padding after it', () {
    final inner = Uint8List(5 + 111)
      ..[0] = PacketType.commandResponse
      ..[2] = Cmd.getHello
      ..[4] = 1
      ..setAll(5, body(cert: 86400));
    final f = parseFrame(buildFrame(inner, profile: BandProfile.gen5),
        profile: BandProfile.gen5)!;
    expect(f.inner.length, inner.length);
    final h = parseCommandResponse(f.inner, profile: BandProfile.gen5)!
        .decoded['gen5_hello'] as Gen5HelloInfo;
    expect(h.certSecondsLeft, 86400);
  });

  test('a revision-1 body never yields a lock state', () {
    // Body 103 is the error byte there and 107+ is padding.
    final h =
        Gen5HelloInfo.parse(body(revision: 1, flags: 0x40, cert: 99))!;
    expect(h.dataLocked, isNull);
    expect(h.certSecondsLeft, isNull);
    expect(h.errorByte, 0x40);
  });

  test('a short revision-3 body yields no lock state', () {
    final h = Gen5HelloInfo.parse(body(length: 110, flags: 0x40))!;
    expect(h.dataLocked, isNull);
    expect(h.certSecondsLeft, isNull);
  });

  test('a certificate time beyond a year is omitted', () {
    const max = Gen5HelloInfo.maxCertSeconds;
    expect(Gen5HelloInfo.parse(body(cert: max))!.certSecondsLeft, max);
    expect(Gen5HelloInfo.parse(body(cert: max + 1))!.certSecondsLeft, isNull);
    expect(
        Gen5HelloInfo.parse(body(cert: 0xFFFFFFFF))!.certSecondsLeft, isNull);
  });

  test('the request differs from the first hello only in its revision', () {
    final inner = parseFrame(gen5HelloRev3(seq: 7), profile: BandProfile.gen5);
    expect(inner, isNotNull);
    expect(gen5HelloRev3(seq: 1), isNot(gen5ClientHello()));
    expect(gen5HelloRev3(seq: 1).sublist(0, 11),
        gen5ClientHello().sublist(0, 11));
    expect(gen5HelloRev3(seq: 1)[11], 3);
  });
}
