// v24_packed_optical.dart — a short optical slice packed across WHOOP 4 v24
// historical records.
//
// The low nibble of inner[30] (bits 8-11 of the u16 that R24.ppgGreen reads at
// inner[29]) is not a per-record value. Read over a window it is a byte stream:
//
// - A window starts at a record with inner[30] bit 7 set and runs 914
//   consecutive records. Nibble n is inner[30] & 0x0F of record n, and byte j
//   is nibble 2j | nibble 2j+1 << 4, giving 457 bytes.
// - Bytes 0-4 are a fixed prefix, 02 00 c8 01 00. Bytes 5-451 are 149
//   little-endian sign-magnitude 24-bit values. Bytes 452-456 are zero.
// - The 149 values are the first differences of R11 slot 1 lane A over the
//   R11 frames of the marker record and the two records before it: 150
//   samples, about 2.9 s at about 52 Hz. They are scaled so that the largest
//   |difference| is 2^23 - 1 (seen as 8,388,606 or 8,388,607).
// - The scale itself is not stored. Because the true differences are
//   integers, the smallest integer scale that turns every value back into a
//   near-integer is an estimate of it; see [estimateV24PackedScale]. It is an
//   estimate, not a decoded value: a window whose differences are all small
//   beside one peak also fits a smaller scale, so the estimate can be wrong.
//
// How it was checked (one WHOOP 4.0, firmware harvard 41.17.6.0, 170,111
// distinct v24 records, joined to live R11 frames by exact device tick):
// - 182 windows were complete by record counter. All 182 have the prefix.
// - 21 of them cross a time gap. The counter keeps counting across the gap,
//   so 914 consecutive counters can span far more than the ~878 s of an
//   intact window (913 to 296,356 s were seen). None of those 21 matches the
//   optical signal. 20 have a nonzero byte 452; one has a clean trailer, so
//   [parseV24PackedOpticalWindow] checks the time span as well.
// - 21 intact windows have all three R11 frames. Against slot 1 lane A, every
//   one correlates at r = 1.0000; lane B does not (-0.47 to 0.997). Rescaled by
//   the live max |difference|, 3,129 of 3,129 values give the exact integer
//   difference.
// - The strap does not round exactly: only 0-5 of 149 values per window equal
//   exact rounding. Rescaled, the error is at most 0.069 of a difference
//   count, hence the 0.1 tolerance.
// - The estimate equals the live scale in 21 of 21. The true scale's worst
//   residual was 0.069; the best smaller candidate's was at least 0.339. It
//   gives an estimate for all 161 intact windows (196 / 309 / 478 counts at the
//   quartiles; one motion window needs about 109,000). At the estimate, at
//   least 67% of each window's differences are nonzero (98.7% at the 5th
//   percentile); the estimate is withheld below 50%.
// Which LED/photodiode slot 1 lane A is, and the slice's absolute level, are
// not established: the window holds differences only.

import 'dart:typed_data';

import 'constants.dart';

/// Records in one packed optical window.
const int v24PackedWindowRecords = 914;

/// Largest packed magnitude, 2^23 - 1.
const int v24PackedFullScale = 0x7FFFFF;

/// The fixed first five packed bytes of every window seen.
const List<int> v24PackedPrefix = [0x02, 0x00, 0xc8, 0x01, 0x00];

/// One decoded window. See [parseV24PackedOpticalWindow].
class V24PackedOpticalWindow {
  /// Record counter (inner[3:7]) of the marker record. The slice covers the
  /// R11 frames of this record and the two records before it.
  final int markerCounter;

  /// The 149 packed values: lane A differences scaled so the largest
  /// |value| is about 2^23 - 1.
  final List<int> normalized;

  /// An ESTIMATE of the scale (the slice's largest |difference| in R11
  /// counts), from [estimateV24PackedScale], or null when there is none. It is
  /// not stored in the window and can be wrong; see [estimateV24PackedScale].
  final int? scaleEstimate;

  const V24PackedOpticalWindow({
    required this.markerCounter,
    required this.normalized,
    required this.scaleEstimate,
  });

  /// The 149 lane A differences, in R11 counts only if [scale] is right.
  /// The caller supplies the scale: a validated one (for example from a live
  /// R11 frame of the marker record), or [scaleEstimate] if an estimate is
  /// acceptable. Without either, use [normalized].
  List<int> differencesAt(int scale) =>
      [for (final v in normalized) (v * scale / v24PackedFullScale).round()];

  /// The 150 lane A samples at [scale] (see [differencesAt]), relative to
  /// [start]. The window does not store the absolute level, so [start] is the
  /// caller's choice (0 gives a trace relative to the first sample).
  List<int> samplesAt(int scale, {int start = 0}) {
    final out = <int>[start];
    for (final x in differencesAt(scale)) {
      out.add(out.last + x);
    }
    return out;
  }
}

// Nominal record spacing on the strap that was checked (0.96143 s), the
// slack allowed on the 913 steps of a window, and the range allowed for each
// step (intact windows: 0.946 to 0.989 s; this range alone rejects all 21
// gap-broken windows seen).
const double _recordSeconds = 0.96143;
const double _spanToleranceSeconds = 2.0;
const double _minStepSeconds = 0.90;
const double _maxStepSeconds = 1.02;

double _tick(ByteData v) =>
    v.getUint32(7, Endian.little) + v.getUint16(11, Endian.little) / 32768;

int _signMagnitude24(List<int> b, int o) {
  final raw = b[o] | b[o + 1] << 8 | b[o + 2] << 16;
  final mag = raw & 0x7FFFFF;
  return raw & 0x800000 != 0 ? -mag : mag;
}

/// Decodes one packed optical window, or returns null when [inners] is not an
/// intact window: exactly [v24PackedWindowRecords] v24 historical inner
/// records (packet-type byte first, at least 31 bytes), the first with
/// inner[30] bit 7 set, consecutive record counters, every step between
/// records 0.90 to 1.02 s and a first-to-last span of about 913 record
/// periods (no time gap or rollback), the fixed prefix, a zero trailer, and a
/// largest |value| of 2^23 - 2 or 2^23 - 1 (every intact window seen).
V24PackedOpticalWindow? parseV24PackedOpticalWindow(List<Uint8List> inners) {
  if (inners.length != v24PackedWindowRecords) return null;
  for (final r in inners) {
    if (r.length < 31 || r[0] != PacketType.historicalData || r[1] != 24) {
      return null;
    }
  }
  if (inners.first[30] & 0x80 == 0) return null;
  final views = [for (final r in inners) ByteData.sublistView(r)];
  final first = views.first.getUint32(3, Endian.little);
  for (var i = 1; i < views.length; i++) {
    if (views[i].getUint32(3, Endian.little) != first + i) return null;
  }
  for (var i = 1; i < views.length; i++) {
    final step = _tick(views[i]) - _tick(views[i - 1]);
    if (step < _minStepSeconds || step > _maxStepSeconds) return null;
  }
  final span = _tick(views.last) - _tick(views.first);
  if ((span - (v24PackedWindowRecords - 1) * _recordSeconds).abs() >
      _spanToleranceSeconds) {
    return null;
  }
  final packed = [
    for (var j = 0; j < v24PackedWindowRecords ~/ 2; j++)
      (inners[2 * j][30] & 0x0F) | (inners[2 * j + 1][30] & 0x0F) << 4,
  ];
  for (var j = 0; j < v24PackedPrefix.length; j++) {
    if (packed[j] != v24PackedPrefix[j]) return null;
  }
  for (var j = 452; j < packed.length; j++) {
    if (packed[j] != 0) return null;
  }
  final normalized = [
    for (var k = 0; k < 149; k++) _signMagnitude24(packed, 5 + 3 * k),
  ];
  final peak = normalized.fold<int>(0, (m, v) => v.abs() > m ? v.abs() : m);
  if (peak < v24PackedFullScale - 1) return null;
  return V24PackedOpticalWindow(
    markerCounter: first,
    normalized: normalized,
    scaleEstimate: estimateV24PackedScale(normalized),
  );
}

/// Estimates the scale: the smallest integer g (1..[limit]) for which every
/// value × g / (2^23 - 1) is within [tolerance] of an integer. Returns null
/// when [normalized] is empty or all zero, when no g fits, or when fewer than
/// [minNonZeroFraction] of the differences that g implies are nonzero.
///
/// This is an estimate, not a decoded value. A smaller g fits whenever the
/// non-peak differences are small beside the peak: for differences
/// [300, 1, 1, ...] every value is within 0.0034 of an integer at g = 1, which
/// implies [1, 0, 0, ...]. The nonzero guard withholds such a fit instead of
/// searching further. It was chosen on one strap, where at the estimate at
/// least 67% of every window's differences were nonzero, so it lowers the risk
/// without removing it. If every true difference shared a common factor m, the
/// estimate would also be the scale divided by m.
///
/// The default [limit], 2^20, is the largest possible difference between two
/// R11 samples (they stay within ±(2^19 - 1)).
int? estimateV24PackedScale(List<int> normalized,
    {int limit = 1 << 20,
    double tolerance = 0.1,
    double minNonZeroFraction = 0.5}) {
  // Zeros fit every g, so they are skipped; the largest values are tested
  // first, so a wrong g usually fails on the first one or two.
  final f = [
    for (final v in normalized)
      if (v != 0) v / v24PackedFullScale,
  ]..sort((a, b) => b.abs().compareTo(a.abs()));
  if (f.isEmpty) return null;
  for (var g = 1; g <= limit; g++) {
    var ok = true;
    for (final x in f) {
      final z = x * g;
      if ((z - z.roundToDouble()).abs() >= tolerance) {
        ok = false;
        break;
      }
    }
    if (!ok) continue;
    final nonZero = f.where((x) => (x * g).round() != 0).length;
    return nonZero >= minNonZeroFraction * normalized.length ? g : null;
  }
  return null;
}
