// Labrador R16 live raw ECG (type 43 / revision 16) and opcode 126.
// Synthetic, labelled fixtures: the command frame is the one documented in
// protocol issue #83; the ECG packet is built here, byte by byte, from the
// documented layout (3 samples, not the 500 a real frame carries).

import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

/// b0 = lead(1) fast(1) 0000 hi2, then the middle and low bytes.
List<int> sample({required int value, bool lead = true, bool fast = false}) {
  final u = value & 0x3FFFF;
  return [
    (lead ? 0x80 : 0) | (fast ? 0x40 : 0) | (u >> 16),
    (u >> 8) & 0xff,
    u & 0xff,
  ];
}

Uint8List ecgInner({
  int type = 0x2B,
  int rev = 16,
  int seconds = 1793310014,
  int sub = 983,
  int quality = 3,
  List<List<int>>? samples,
  int declared = -1,
  List<int> tail = const [1, 2, 3, 4],
}) {
  final s = samples ??
      [
        sample(value: 173),
        sample(value: -1389, fast: true),
        sample(value: 16600, lead: false),
      ];
  final b = BytesBuilder()
    ..add([type, rev, 0, 9, 0, 0, 0])
    ..add((ByteData(4)..setUint32(0, seconds, Endian.little)).buffer.asUint8List())
    ..add((ByteData(2)..setUint16(0, sub, Endian.little)).buffer.asUint8List())
    ..add([quality])
    ..add(List.filled(10, 0))
    ..add((ByteData(2)..setUint16(0, declared < 0 ? s.length : declared, Endian.little))
        .buffer
        .asUint8List());
  for (final x in s) {
    b.add(x);
  }
  b.add(tail);
  return b.toBytes();
}

String hex(Uint8List b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join(' ');

void main() {
  test('opcode 126 builder is byte-identical to the documented frame', () {
    final f = cmdLabradorLiveRawEcg(0x2F);
    expect(Cmd.labradorLiveRawEcg, 126);
    expect(hex(f), 'aa 01 0c 00 00 01 e7 41 23 2f 7e 01 01 00 00 00 cd d1 da 9f');
    expect(f, buildCommand(0x2F, 126, [1, 1, 0, 0, 0], BandProfile.gen5));
  });

  group('R16 live ECG parse', () {
    test('named fields and 18-bit signed samples', () {
      final e = LabradorR16Ecg.parse(ecgInner())!;
      expect(e.isLive, isTrue);
      expect(e.strapSeconds, 1793310014);
      expect(e.subseconds, 983);
      expect(e.strapTime, closeTo(1793310014 + 983 / 32768, 1e-9));
      expect(e.quality, 3);
      expect(e.sampleCount, 3);
      expect(e.samples, [173, -1389, 16600]);
      expect(e.leadOn, [true, true, false]);
      expect(e.fastRecovery, [false, true, false]);
      expect(e.tail, [1, 2, 3, 4]);
    });

    test('18-bit extremes', () {
      final e = LabradorR16Ecg.parse(ecgInner(samples: [
        sample(value: 131071),
        sample(value: -131072),
        sample(value: -1),
      ]))!;
      expect(e.samples, [131071, -131072, -1]);
    });

    test('stored type 47 only with allowStored', () {
      final stored = ecgInner(type: 0x2F);
      expect(LabradorR16Ecg.parse(stored), isNull);
      expect(LabradorR16Ecg.parse(stored, allowStored: true)!.isLive, isFalse);
    });

    test('other revisions, short, oversized and truncated packets are null', () {
      expect(LabradorR16Ecg.parse(ecgInner(rev: 17)), isNull);
      expect(LabradorR16Ecg.parse(Uint8List(10)), isNull);
      expect(LabradorR16Ecg.parse(ecgInner(declared: 501)), isNull);
      // Declares 5 samples but carries 3 and a 4-byte tail: 3*5 > 9 + 4.
      expect(LabradorR16Ecg.parse(ecgInner(declared: 5)), isNull);
    });

    test('tryParseFrame requires a decodable frame', () {
      final raw = buildFrame(ecgInner(), profile: BandProfile.gen5);
      final good = parseFrame(raw, profile: BandProfile.gen5)!;
      expect(LabradorR16Ecg.tryParseFrame(good)!.samples, [173, -1389, 16600]);
      final bad = Uint8List.fromList(raw)..[raw.length - 1] ^= 0xff;
      expect(LabradorR16Ecg.tryParseFrame(parseFrame(bad, profile: BandProfile.gen5)!),
          isNull);
    });
  });
}
