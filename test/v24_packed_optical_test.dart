import 'dart:math' as math;
import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

// A synthetic window built to the measured layout (see v24_packed_optical.dart):
// a known 150-sample integer trace, its 149 differences scaled so the largest
// is 2^23 - 1, packed as sign-magnitude 24-bit values behind the fixed prefix,
// and spread one nibble per record over inner[30] of 914 v24 records.

List<int> _trace() => [
      for (var i = 0; i < 150; i++)
        150000 +
            (2000 * math.sin(2 * math.pi * i / 50)).round() +
            (i * 7 % 13) -
            6,
    ];

List<int> _diffs(List<int> x) =>
    [for (var i = 1; i < x.length; i++) x[i] - x[i - 1]];

// The strap does not round exactly: in 21 real windows checked against live
// R11, only 0-5 of 149 values equal round(|d| * (2^23 - 1) / peak). Each value
// is off by up to about 2,000 packed counts, which is at most 0.069 of a
// difference count once rescaled. [error] (in difference counts, for value i)
// imitates that; the peak value stays at full scale, as on the strap.
List<int> _packed(List<int> d,
    {List<int> trailer = const [0, 0, 0, 0, 0], double Function(int)? error}) {
  final peak = d.map((v) => v.abs()).reduce(math.max);
  final out = <int>[...v24PackedPrefix];
  for (var i = 0; i < d.length; i++) {
    final v = d[i];
    final e = v.abs() == peak || error == null ? 0.0 : error(i);
    final m = ((v.abs() + e) * v24PackedFullScale / peak).round();
    final raw = v < 0 ? m | 0x800000 : m;
    out.addAll([raw & 0xFF, raw >> 8 & 0xFF, raw >> 16 & 0xFF]);
  }
  out.addAll(trailer);
  return out;
}

List<Uint8List> _records(List<int> packed,
    {int gapAfter = -1, double gapSeconds = 0, bool marker = true}) {
  final out = <Uint8List>[];
  var t = 1781000000.0;
  for (var i = 0; i < 914; i++) {
    if (i == gapAfter + 1 && gapAfter >= 0) t += gapSeconds;
    final r = Uint8List(96);
    final v = ByteData.sublistView(r);
    r[0] = PacketType.historicalData;
    r[1] = 24;
    v.setUint32(3, 5000000 + i, Endian.little);
    v.setUint32(7, t.floor(), Endian.little);
    v.setUint16(11, ((t - t.floor()) * 32768).floor(), Endian.little);
    final byte = packed[i ~/ 2];
    final nibble = i.isEven ? byte & 0x0F : byte >> 4;
    r[30] = nibble | (i == 0 && marker ? 0x80 : 0) | 0x40; // 0x40: a state bit
    out.add(r);
    t += 0.96143;
  }
  return out;
}

void main() {
  group('WHOOP 4 v24 packed optical window', () {
    final x = _trace();
    final d = _diffs(x);

    test('decodes the 149 values and recovers the scale and the trace', () {
      final w = parseV24PackedOpticalWindow(_records(_packed(d)))!;
      expect(w.markerCounter, 5000000);
      expect(w.normalized, hasLength(149));
      expect(w.normalized.map((v) => v.abs()).reduce(math.max),
          v24PackedFullScale);
      expect(w.scaleEstimate, d.map((v) => v.abs()).reduce(math.max));
      expect(w.differencesAt(w.scaleEstimate!), d);
      expect(w.samplesAt(w.scaleEstimate!, start: x.first), x);
      expect(w.samplesAt(w.scaleEstimate!).first, 0);
    });

    test('the scale survives the strap-like rounding error (up to 0.07)', () {
      final w = parseV24PackedOpticalWindow(
          _records(_packed(d, error: (i) => 0.07 * math.sin(1.7 * i + 0.3))))!;
      final exact = _packed(d);
      final packed = _packed(d, error: (i) => 0.07 * math.sin(1.7 * i + 0.3));
      expect(
          [for (var j = 5; j < 452; j++) packed[j] != exact[j]].where((x) => x),
          isNotEmpty);
      expect(w.scaleEstimate, d.map((v) => v.abs()).reduce(math.max));
      expect(w.differencesAt(w.scaleEstimate!), d);
      expect(w.samplesAt(w.scaleEstimate!, start: x.first), x);
    });

    test('an error past the 0.1 tolerance does not give the true scale', () {
      final w = parseV24PackedOpticalWindow(
          _records(_packed(d, error: (i) => i.isEven ? 0.15 : -0.15)))!;
      expect(w.scaleEstimate, isNot(d.map((v) => v.abs()).reduce(math.max)));
    });

    test('one peak over small differences: no estimate, values kept', () {
      // A smaller scale fits this: at g = 1 every value is within 0.0034 of an
      // integer (it implies [1, 0, 0, ...]). The estimate must be withheld,
      // not returned as 1, and the normalized values must stay usable.
      final spike = [300, for (var i = 0; i < 148; i++) 1];
      final w = parseV24PackedOpticalWindow(_records(_packed(spike)))!;
      expect(w.scaleEstimate, isNull);
      expect(w.normalized.first, v24PackedFullScale);
      expect(w.differencesAt(300), spike);
      expect(w.samplesAt(300, start: 100000).last, 100448);
    });

    test('a window that crosses a time gap is rejected', () {
      expect(
          parseV24PackedOpticalWindow(
              _records(_packed(d), gapAfter: 400, gapSeconds: 3600)),
          isNull);
    });

    test('a counter gap, a missing marker or a nonzero trailer is rejected',
        () {
      final gap = _records(_packed(d));
      ByteData.sublistView(gap[500]).setUint32(3, 7, Endian.little);
      expect(parseV24PackedOpticalWindow(gap), isNull);
      expect(parseV24PackedOpticalWindow(_records(_packed(d), marker: false)),
          isNull);
      expect(
          parseV24PackedOpticalWindow(
              _records(_packed(d, trailer: [8, 0, 0, 0, 0]))),
          isNull);
    });

    test('a jump that later rolls back, or a short jump, is rejected', () {
      final r = _records(_packed(d));
      // A 30 s jump at record 300, rolled back at record 301: the span stays
      // intact, but two steps are far off.
      final v = ByteData.sublistView(r[300]);
      v.setUint32(7, v.getUint32(7, Endian.little) + 30, Endian.little);
      expect(parseV24PackedOpticalWindow(r), isNull);
      // A 1.5 s jump: under the 2 s span slack, but one step is 2.46 s.
      expect(
          parseV24PackedOpticalWindow(
              _records(_packed(d), gapAfter: 600, gapSeconds: 1.5)),
          isNull);
    });

    test('a window whose largest value is not full scale is rejected', () {
      final p = _packed(d);
      final zeros = [
        ...p.sublist(0, 5),
        for (var j = 5; j < 452; j++) 0,
        ...p.sublist(452),
      ];
      expect(parseV24PackedOpticalWindow(_records(zeros)), isNull);
    });

    test('empty or all-zero input gives no scale estimate', () {
      expect(estimateV24PackedScale([]), isNull);
      expect(estimateV24PackedScale(List.filled(149, 0)), isNull);
    });

    test('a window with no fitting scale finishes quickly', () {
      // Many zeros and values that fit no scale up to 2^20.
      final values = [
        v24PackedFullScale,
        for (var i = 0; i < 100; i++) 0,
        for (var i = 0; i < 48; i++) 1234567 + 7919 * i,
      ];
      final sw = Stopwatch()..start();
      expect(estimateV24PackedScale(values), isNull);
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('anything but exactly 914 v24 records is rejected', () {
      final r = _records(_packed(d));
      expect(parseV24PackedOpticalWindow(r.sublist(1)), isNull);
      r[3][1] = 25;
      expect(parseV24PackedOpticalWindow(r), isNull);
    });

    test('no scale is returned when none fits under the limit', () {
      final w = parseV24PackedOpticalWindow(_records(_packed(d)))!;
      expect(estimateV24PackedScale(w.normalized, limit: w.scaleEstimate! - 1),
          isNull);
    });
  });
}
