// The capacitive touch sensor in v24 records, asserted on the real records in
// decode_parity_cases.json (a strap that was worn throughout), plus altered
// copies for the states that corpus does not contain.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

void main() {
  late final List<Uint8List> records;
  setUpAll(() {
    final cases = json
        .decode(File('decode_parity_cases.json').readAsStringSync()) as List;
    records = [
      for (final c in cases)
        if (((c as Map)['hex'] as String).length == 192)
          hexToBytes(c['hex'] as String),
    ].where((b) => b[1] == 24).toList();
    expect(records.length, 1887);
  });

  Uint8List change(Map<int, int> bytes) {
    final b = Uint8List.fromList(records.first);
    bytes.forEach((k, v) => b[k] = v);
    return b;
  }

  test('every real record has exactly one state, and the 4.9 % flag fits', () {
    for (final b in records) {
      final c = parseV24Contact(b)!;
      expect(c.state, V24TouchState.touching);
      expect(c.firmContactFlag,
          1000 * (c.count1 - c.reference1) >= 49 * c.reference1);
    }
  });

  test('the four values are the bytes R24 publishes under other names', () {
    for (final b in records) {
      final c = parseV24Contact(b)!, r = parseR24(b)!;
      expect(c.reference1, r.spo2RedRaw);
      expect(c.reference2, r.spo2IrRaw);
      // ignore: deprecated_member_use_from_same_package
      expect(c.count1, r.skinTempRaw);
      expect(c.count2, r.ambientRaw);
    }
  });

  test('each state has its own bit; other bits do not change it', () {
    V24TouchState? at(int b14) => parseV24Contact(change({14: b14}))?.state;
    expect(at(0x08), V24TouchState.notTouching);
    expect(at(0x40), V24TouchState.touching);
    expect(at(0x80), V24TouchState.undecided);
    expect(at(0x08 | 0x37), V24TouchState.notTouching);
  });

  // Altered copies: combinations a strap has sent that the corpus lacks.
  test('the flag and the state are read independently', () {
    final undecided = parseV24Contact(change({14: 0x80 | 0x04}))!;
    expect(undecided.state, V24TouchState.undecided);
    expect(undecided.firmContactFlag, isTrue);
    final touching = parseV24Contact(change({14: 0x40}))!;
    expect(touching.state, V24TouchState.touching);
    expect(touching.firmContactFlag, isFalse);
  });

  test('the flag is the bit as sent, not recomputed from the counts', () {
    // reference 1000, count 1049: exactly at the threshold.
    final at = {64: 0xe8, 65: 0x03, 68: 0x19, 69: 0x04};
    final clear = parseV24Contact(change({...at, 14: 0x40}))!;
    expect(clear.reference1, 1000);
    expect(clear.count1, 1049);
    expect(clear.firmContactFlag, isFalse);
    // count 1048: just below it.
    final set = parseV24Contact(change({...at, 68: 0x18, 14: 0x44}))!;
    expect(set.count1, 1048);
    expect(set.firmContactFlag, isTrue);
  });

  test('a record without exactly one state bit is refused', () {
    for (final b14 in [0x00, 0x37, 0x48, 0x88, 0xc0, 0xc8]) {
      expect(parseV24Contact(change({14: b14})), isNull);
    }
  });

  test('other versions, packet types and lengths are refused', () {
    expect(parseV24Contact(change({1: 25})), isNull);
    expect(parseV24Contact(change({1: 12})), isNull);
    expect(parseV24Contact(change({0: 0x2b})), isNull);
    expect(
        parseV24Contact(Uint8List.sublistView(records.first, 0, 95)), isNull);
    expect(parseV24Contact(Uint8List(0)), isNull);
  });
}
