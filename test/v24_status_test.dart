// The v24 record tail (inner[72:92]) — every structural claim in
// v24_status.dart, asserted against the real v24 records already in
// decode_parity_cases.json, plus hand-built records for the states that
// corpus does not contain (a measurement window, a clipped lane).

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

List<Uint8List> _realV24Records() {
  final cases =
      json.decode(File('decode_parity_cases.json').readAsStringSync()) as List;
  final out = <Uint8List>[];
  for (final c in cases) {
    final hex = (c as Map)['hex'] as String;
    if (hex.length != 192) continue;
    final b = hexToBytes(hex);
    if (b[1] == 24) out.add(b);
  }
  return out;
}

int _counter(Uint8List b) => b.buffer
    .asByteData(b.offsetInBytes, b.lengthInBytes)
    .getUint32(3, Endian.little);

Uint8List _with(Uint8List base, Map<int, int> bytes) {
  final b = Uint8List.fromList(base);
  bytes.forEach((k, v) => b[k] = v);
  return b;
}

void main() {
  late final List<Uint8List> records;
  setUpAll(() {
    records = _realV24Records()..sort((a, b) => _counter(a) - _counter(b));
    // 1,887 entries; several decoder kinds reuse one frame, so fewer distinct.
    expect(records.length, 1887, reason: 'v24 entries in the corpus');
    expect({for (final b in records) b.join(',')}.length, 629);
  });

  group('v24 tail on the real corpus', () {
    test('every record decodes; the control words carry slot index 0/1/2', () {
      for (final b in records) {
        final s = parseV24Status(b);
        expect(s, isNotNull);
        expect([for (final w in s!.slots) w.slotIndex], [0, 1, 2]);
      }
    });

    test('slots 2 and 3 are off, slot 1 has a known drive value', () {
      for (final b in records) {
        final s = parseV24Status(b)!;
        expect(s.slots[1].configuredOff, isTrue);
        expect(s.slots[2].configuredOff, isTrue);
        expect(s.slotsConfiguredOn, isFalse);
        expect(s.measurementWindowByte, 0);
        expect(s.percentLikeValue, isNull);
        expect(s.slots[0].configuredOff, isFalse);
        expect(s.slots[0].driveParam, isIn([2200, 3350]));
        expect(v24NextSlot1Descriptor(s.slots[0])!.length, 25);
      }
    });

    test('the step-like counter never decreases across 8 h of records', () {
      var prev = -1;
      for (final b in records) {
        final v = parseV24Status(b)!.stepLikeCounter;
        expect(v, greaterThanOrEqualTo(prev));
        prev = v;
      }
      expect(parseV24Status(records.first)!.stepLikeCounter, 3153);
      expect(parseV24Status(records.last)!.stepLikeCounter, 6248);
    });

    test('the temperature candidate stays in 348-354', () {
      for (final b in records) {
        final t = parseV24Status(b)!.temperatureCandidateRaw;
        expect(t, inInclusiveRange(348, 354));
      }
    });

    test('the temperature candidate is read from inner[72:74], u16 LE', () {
      for (final (lo, hi, want) in const [
        (0x34, 0x12, 0x1234),
        (0xcd, 0x00, 205),
        (0x00, 0x02, 512),
      ]) {
        final s = parseV24Status(_with(records.first, {72: lo, 73: hi}))!;
        expect(s.temperatureCandidateRaw, want);
      }
    });

    test('the activity state is the same two bits as inner[30] bits 5-6', () {
      for (final b in records) {
        final s = parseV24Status(b)!;
        expect(s.activityState.index, (b[30] >> 5) & 3);
      }
    });

    test('the motion byte is zero in every STILL record', () {
      var still = 0;
      for (final b in records) {
        final s = parseV24Status(b)!;
        if (s.activityState == V24ActivityState.still) {
          still++;
          expect(s.motionByte, 0);
        }
      }
      expect(still, 237);
    });
  });

  group('v24 beat confidence and motion on the real corpus', () {
    // Distinct records in time order; beats are the i16 R-R slots at
    // inner[19/21/23/25] (zero = empty). Artefact: outside 300-2000 ms or more
    // than 25 % from the median of 9 neighbouring beats.
    late List<Uint8List> distinct;
    late List<(int, int)> beats; // (record index, rr)
    late List<bool> artefact;
    setUpAll(() {
      int u16(Uint8List b, int o) => b[o] | (b[o + 1] << 8);
      int u32(Uint8List b, int o) => u16(b, o) | (u16(b, o + 2) << 16);
      distinct = [
        for (final k in {for (final b in records) b.join(','): b}.values) k
      ]..sort((a, b) {
          final c = u32(a, 7) - u32(b, 7);
          return c != 0 ? c : u16(a, 11) - u16(b, 11);
        });
      beats = [];
      for (var i = 0; i < distinct.length; i++) {
        for (final o in [19, 21, 23, 25]) {
          var v = u16(distinct[i], o);
          if (v >= 0x8000) v -= 0x10000;
          if (v > 0) beats.add((i, v));
        }
      }
      final rr = [for (final b in beats) b.$2];
      artefact = [
        for (var k = 0; k < rr.length; k++)
          () {
            final w = rr.sublist(
                k - 4 < 0 ? 0 : k - 4, k + 5 > rr.length ? rr.length : k + 5)
              ..sort();
            final m = w[w.length ~/ 2];
            return rr[k] < 300 || rr[k] > 2000 || (rr[k] - m).abs() > 0.25 * m;
          }()
      ];
    });

    (int, int) share(bool Function(V24Status) pick) {
      var art = 0, n = 0;
      for (var k = 0; k < beats.length; k++) {
        if (!pick(parseV24Status(distinct[beats[k].$1])!)) continue;
        n++;
        if (artefact[k]) art++;
      }
      return (art, n);
    }

    test('425 beats; artefact share by beatConfidence bin', () {
      expect(beats.length, 425);
      expect(share((s) => s.beatConfidence == 255), (8, 90)); // 8.9 %
      expect(share((s) => s.beatConfidence >= 200 && s.beatConfidence <= 254),
          (127, 310)); // 41 %
      expect(share((s) => s.beatConfidence >= 150 && s.beatConfidence <= 199),
          (13, 25)); // 52 %
      expect(share((s) => s.beatConfidence < 150), (0, 0));
    });

    test('quality flag byte 28 bit 0: set vs clear artefact share', () {
      expect(share((s) => s.qualityFlags28 & 1 == 1), (108, 229)); // 47 %
      expect(share((s) => s.qualityFlags28 & 1 == 0), (40, 196)); // 20 %
    });

    test('the raw fields are read from inner[27], [28], [31]', () {
      for (final b in records) {
        final s = parseV24Status(b)!;
        expect(s.qualityFlags27, b[27]);
        expect(s.qualityFlags28, b[28]);
        expect(s.beatConfidence, b[31]);
      }
      expect(parseV24Status(_with(records.first, {31: 7}))!.beatConfidence, 7);
    });

    test('motion intensity: still median 0.008, none above 0.03; wake 0.041',
        () {
      double median(List<double> v) {
        final s = [...v]..sort();
        return s[s.length ~/ 2];
      }

      final still = <double>[], wake = <double>[];
      for (final b in distinct) {
        final s = parseV24Status(b)!;
        expect(s.motionIntensityRaw, isNotNull);
        (s.activityState == V24ActivityState.still
                ? still
                : s.activityState == V24ActivityState.wake
                    ? wake
                    : throw StateError('corpus has only still and wake'))
            .add(s.motionIntensityRaw!);
      }
      expect((still.length, wake.length), (79, 550));
      expect(median(still), closeTo(0.008, 0.0005));
      expect(still.where((v) => v > 0.03), isEmpty);
      expect(median(wake), closeTo(0.041, 0.0005));
      expect(wake.where((v) => v > 0.03).length / wake.length,
          closeTo(0.68, 0.005));
    });

    test('a non-finite float at inner[32] is null, not a number', () {
      final nan = _with(records.first, {32: 0, 33: 0, 34: 0xc0, 35: 0x7f});
      expect(parseV24Status(nan)!.motionIntensityRaw, isNull);
    });
  });

  group('v24 tail — states the corpus does not contain', () {
    test('slots 2 and 3 configured on', () {
      // Drive codes 11/6: live R11 showed slot 2 drive 12750 and slot 3 drive
      // 4250 for them. The lane codes here are edited in.
      final b = _with(records.first, {76: 0x01, 77: 0x0b, 78: 0x92, 79: 0x06});
      final s = parseV24Status(_with(b, {82: 97}))!;
      expect(s.slotsConfiguredOn, isTrue);
      expect(s.slots[1].driveParam, 12750);
      expect(s.slots[2].driveParam, 4250);
      expect(s.slots[2].laneAParam, 800);
      expect(s.slots[2].laneBParam, 1600);
      expect(s.percentLikeValue, 97);
      // Only 77-100 counts; the raw byte is always kept.
      for (final v in [0, 76, 101, 160]) {
        final o = parseV24Status(_with(b, {82: v}))!;
        expect(o.percentLikeValue, isNull);
        expect(o.measurementWindowByte, v);
      }
      for (final v in [77, 100]) {
        expect(parseV24Status(_with(b, {82: v}))!.percentLikeValue, v);
      }
    });

    test('percentLikeValue opens only for drive pairs 11/6 to 11/11', () {
      for (var c2 = 0; c2 < 16; c2++) {
        for (var c3 = 0; c3 < 16; c3++) {
          final s =
              parseV24Status(_with(records.first, {77: c2, 79: c3, 82: 97}))!;
          final allowed = c2 == 11 && c3 >= 6 && c3 <= 11;
          expect(s.percentLikeValue, allowed ? 97 : isNull, reason: '$c2/$c3');
          expect(s.measurementWindowByte, 97);
          final known2 = c2 == 11, known3 = c3 == 6 || c3 == 10;
          expect(
              s.slotsConfiguredOn,
              c2 == 12 || c3 == 12
                  ? isFalse
                  : known2 && known3
                      ? isTrue
                      : isNull,
              reason: '$c2/$c3');
        }
      }
    });

    test('single-byte fields come from their own offsets', () {
      final s = parseV24Status(
          _with(records.first, {82: 11, 84: 22, 85: 33, 86: 44, 87: 55}))!;
      expect([s.measurementWindowByte, s.motionByte, s.sessionClassByte],
          [11, 33, 55]);
    });

    test(
        '11/7, 11/8, 11/9, 11/11: the value is exposed, the slot config stays unknown',
        () {
      for (final c3 in [7, 8, 9, 11]) {
        final s =
            parseV24Status(_with(records.first, {77: 11, 79: c3, 82: 89}))!;
        expect(s.percentLikeValue, 89, reason: '11/$c3');
        expect(s.slots[2].driveParam, isNull, reason: '11/$c3');
        expect(s.slotsConfiguredOn, isNull, reason: '11/$c3');
        // Out of range stays closed under an allowed pair.
        for (final v in [76, 101, 160]) {
          expect(
              parseV24Status(_with(records.first, {77: 11, 79: c3, 82: v}))!
                  .percentLikeValue,
              isNull,
              reason: '11/$c3 $v');
        }
      }
      // The idle pair and two near-miss pairs stay closed.
      for (final p in [
        [12, 12],
        [11, 5],
        [11, 12],
        [10, 7]
      ]) {
        final s =
            parseV24Status(_with(records.first, {77: p[0], 79: p[1], 82: 89}))!;
        expect(s.percentLikeValue, isNull, reason: '${p[0]}/${p[1]}');
        expect(s.measurementWindowByte, 89);
      }
    });

    test('drive tables are per slot', () {
      for (var c = 0; c < 16; c++) {
        final s = parseV24Status(_with(records.first, {77: c, 79: c}))!;
        expect(s.slots[1].driveParam, const {11: 12750}[c], reason: 'slot 2');
        expect(s.slots[2].driveParam, const {6: 4250, 10: 10300}[c],
            reason: 'slot 3');
      }
    });

    test('clip flags are per lane', () {
      final a = parseV24Status(_with(records.first, {75: 0x16}))!.slots[0];
      expect([a.laneAClipped, a.laneBClipped], [true, false]);
      final b = parseV24Status(_with(records.first, {75: 0x46}))!.slots[0];
      expect([b.laneAClipped, b.laneBClipped], [false, true]);
    });

    test('slot-1 descriptor and clip flags', () {
      // 0x90 = lane A code 1, lane B code 2; 0x56 = drive code 6 + flags
      // 0x10 (lane A at the ADC ceiling) and 0x40 (lane B).
      final s = parseV24Status(_with(records.first, {74: 0x90, 75: 0x56}))!;
      expect(s.slots[0].laneAClipped, isTrue);
      expect(s.slots[0].laneBClipped, isTrue);
      expect(
        v24NextSlot1Descriptor(s.slots[0]),
        hexToBytes('0032047e04057e04017e04042000000020030520000000'
            '4006'),
      );
    });

    test('fewer than three slots: the slot getters are null, not a throw', () {
      final s = parseV24Status(records.first)!;
      for (final n in [0, 1, 2]) {
        final short = V24Status(
          temperatureCandidateRaw: s.temperatureCandidateRaw,
          slots: s.slots.take(n).toList(),
          activityState: s.activityState,
          measurementWindowByte: 97,
          motionByte: s.motionByte,
          sessionClassByte: s.sessionClassByte,
          stepLikeCounter: s.stepLikeCounter,
          beatConfidence: s.beatConfidence,
          qualityFlags27: s.qualityFlags27,
          qualityFlags28: s.qualityFlags28,
          motionIntensityRaw: s.motionIntensityRaw,
        );
        expect(short.slotsConfiguredOn, isNull, reason: '$n slots');
        expect(short.percentLikeValue, isNull, reason: '$n slots');
      }
    });

    test('hand-built slot-1 lane codes outside 0-3 are rejected', () {
      for (final (a, b) in const [(4, 0), (0, 4), (-1, 0), (0, -1)]) {
        final c = V24SlotControl(
            slotIndex: 0, laneACode: a, laneBCode: b, driveCode: 6, flags: 0);
        expect(() => v24NextSlot1Descriptor(c), throwsArgumentError,
            reason: '$a/$b');
      }
      const ok = V24SlotControl(
          slotIndex: 0, laneACode: 3, laneBCode: 3, driveCode: 6, flags: 0);
      expect(v24NextSlot1Descriptor(ok)!.length, 25);
    });

    test('an unseen drive code is unknown, not interpolated', () {
      final s = parseV24Status(_with(records.first, {75: 0x04}))!;
      expect(s.slots[0].driveParam, isNull);
      expect(v24NextSlot1Descriptor(s.slots[0]), isNull);
    });

    test('not a v24 tail: wrong version, short, or broken slot indices', () {
      expect(parseV24Status(_with(records.first, {1: 25})), isNull);
      expect(
          parseV24Status(Uint8List.sublistView(records.first, 0, 95)), isNull);
      expect(parseV24Status(records.first), isNotNull);
      expect(parseV24Status(Uint8List.fromList([...records.first, 0])), isNull);
      expect(parseV24Status(_with(records.first, {76: 0x00})), isNull);
    });
  });

  group('measurement window byte class', () {
    V24Status at(int c2, int c3, int v) =>
        parseV24Status(_with(records.first, {77: c2, 79: c3, 82: v}))!;

    test('0 is none under any pair', () {
      for (final p in [
        [12, 12],
        [11, 6],
        [11, 11],
        [3, 4]
      ]) {
        final s = at(p[0], p[1], 0);
        expect(s.measurementWindowByteClass, V24WindowByteClass.none);
        expect(s.statusBits, isNull);
        expect(s.percentLikeValue, isNull);
      }
    });

    test('every non-zero byte under a listed pair falls in exactly one class',
        () {
      const seen = {
        0x01, 0x02, 0x03, 0x04, 0x08, 0x10, 0x14, 0x18, 0x20, 0x24, 0x28, //
        0x30, 0x34, 0x38, 0x80, 0x84, 0x88, 0x90, 0x94, 0x98, 0xa0, 0xa4, 0xa8,
      };
      for (var c3 = 6; c3 <= 11; c3++) {
        for (var v = 1; v < 256; v++) {
          final s = at(11, c3, v);
          final cls = s.measurementWindowByteClass;
          if (v >= 77 && v <= 100) {
            expect(cls, V24WindowByteClass.percentLike, reason: '11/$c3 $v');
            expect(s.percentLikeValue, v);
            expect(s.statusBits, isNull);
          } else if (seen.contains(v)) {
            expect(v & 0x40, 0);
            expect(cls, V24WindowByteClass.status, reason: '11/$c3 $v');
            expect(s.statusBits, v);
            expect(s.percentLikeValue, isNull);
          } else {
            expect(cls, V24WindowByteClass.unknown, reason: '11/$c3 $v');
            expect(s.statusBits, isNull);
            expect(s.percentLikeValue, isNull);
          }
          expect(s.measurementWindowByte, v);
        }
      }
    });

    test('unseen bit combinations and non-byte values stay unknown', () {
      // 0x05, 0x40-clear but never seen.
      expect(at(11, 6, 0x05).measurementWindowByteClass,
          V24WindowByteClass.unknown);
      expect(at(11, 6, 0x05).statusBits, isNull);
      final base = parseV24Status(_with(records.first, {77: 11, 79: 8}))!;
      for (final v in [-1, 256, 0x120]) {
        final s = V24Status(
          temperatureCandidateRaw: base.temperatureCandidateRaw,
          slots: base.slots,
          activityState: base.activityState,
          measurementWindowByte: v,
          motionByte: base.motionByte,
          sessionClassByte: base.sessionClassByte,
          stepLikeCounter: base.stepLikeCounter,
          beatConfidence: base.beatConfidence,
          qualityFlags27: base.qualityFlags27,
          qualityFlags28: base.qualityFlags28,
          motionIntensityRaw: base.motionIntensityRaw,
        );
        expect(s.measurementWindowByteClass, V24WindowByteClass.unknown,
            reason: '$v');
        expect(s.statusBits, isNull, reason: '$v');
        expect(s.percentLikeValue, isNull, reason: '$v');
      }
    });

    test('observed status bytes are status; 0x48 is unknown', () {
      for (final v in [0x01, 0x02, 0x03, 0x04, 0x08, 0x10, 0x14, 0x20, 0xa0]) {
        expect(at(11, 8, v).statusBits, v, reason: '$v');
      }
      // 0x48 has bit 0x40 set and is below 77: neither a value nor a status.
      expect(at(11, 8, 0x48).measurementWindowByteClass,
          V24WindowByteClass.unknown);
      // A percent-like value is never read as bits (97 = 0x61 would be 0x01).
      expect(at(11, 6, 97).statusBits, isNull);
    });

    test('non-zero bytes under unlisted pairs are unknown', () {
      for (final p in [
        [12, 12],
        [11, 5],
        [11, 12],
        [10, 6]
      ]) {
        for (final v in [0x20, 97]) {
          final s = at(p[0], p[1], v);
          expect(s.measurementWindowByteClass, V24WindowByteClass.unknown,
              reason: '${p[0]}/${p[1]} $v');
          expect(s.statusBits, isNull);
          expect(s.percentLikeValue, isNull);
        }
      }
    });
  });

  group('v24 R-R stand-ins and the HR gate', () {
    List<int> rrOf(Uint8List b) {
      final v = b.buffer.asByteData(b.offsetInBytes, b.lengthInBytes);
      final n = b[18] < 4 ? b[18] : 4;
      return [
        for (var i = 0; i < n; i++) v.getInt16(19 + 2 * i, Endian.little)
      ];
    }

    test('every boundary interval in the corpus carries the stand-in mark', () {
      var n = 0;
      final seen = <String>{};
      for (final b in records) {
        if (!seen.add(b.join(','))) continue;
        final s = parseV24Status(b)!;
        for (final rr in rrOf(b)) {
          if (rr == 333 || rr == 500 || rr == 2400) {
            n++;
            expect(s.rrStandInMarked, isTrue, reason: '$rr');
            expect(s.isRrStandIn(rr), isTrue, reason: '$rr');
          }
        }
      }
      // 333 ms 19, 2400 ms 4 in the 629 distinct records.
      expect(n, 23);
    });

    test('isRrStandIn needs the mark and an exact boundary value', () {
      final marked = parseV24Status(_with(records.first, {28: 0x01}))!;
      final clear = parseV24Status(_with(records.first, {28: 0x20}))!;
      expect(marked.rrStandInMarked, isTrue);
      expect(clear.rrStandInMarked, isFalse);
      for (final v in [333, 500, 2400]) {
        expect(marked.isRrStandIn(v), isTrue, reason: '$v');
        expect(clear.isRrStandIn(v), isFalse, reason: '$v');
      }
      for (final v in [332, 334, 499, 501, 937, 2399, 2401]) {
        expect(marked.isRrStandIn(v), isFalse, reason: '$v');
      }
      // Other bits of inner[28] do not mark stand-ins.
      for (final f in [0x10, 0x20, 0x40, 0x80, 0xfe]) {
        expect(parseV24Status(_with(records.first, {28: f}))!.rrStandInMarked,
            isFalse,
            reason: '$f');
      }
    });

    test('hrGateSet reads bit 0x04 of inner[27] only', () {
      for (var f = 0; f < 256; f++) {
        final s = parseV24Status(_with(records.first, {27: f}))!;
        expect(s.hrGateSet, f & 0x04 != 0, reason: '$f');
        expect(s.qualityFlags27, f);
      }
      // No corpus record has HR 0 or the gate bit.
      for (final b in records) {
        expect(parseV24Status(b)!.hrGateSet, b[17] == 0);
      }
    });
  });
}
