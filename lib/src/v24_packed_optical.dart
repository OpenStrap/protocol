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
//   near-integer recovers it; see [recoverV24PackedScale].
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
// - Scale recovery finds the live scale in 21 of 21. The true scale's worst
//   residual was 0.069; the best smaller candidate's was at least 0.339. It
//   gives a scale for all 161 intact windows (196 / 309 / 478 counts at the
//   quartiles; one motion window needs about 109,000).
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

  /// The recovered scale (the slice's largest |difference| in R11 counts), or
  /// null when no scale up to 2^20 fits.
  final int? scale;

  const V24PackedOpticalWindow({
    required this.markerCounter,
    required this.normalized,
    required this.scale,
  });

  /// The 149 lane A differences in R11 counts, or null without a [scale].
  List<int>? get differences {
    final g = scale;
    if (g == null) return null;
    return [for (final v in normalized) (v * g / v24PackedFullScale).round()];
  }

  /// The 150 lane A samples, relative to [start]. The window does not store
  /// the absolute level, so [start] is the caller's choice (0 gives a trace
  /// relative to the first sample). Null without a [scale].
  List<int>? samplesFrom(int start) {
    final d = differences;
    if (d == null) return null;
    final out = <int>[start];
    for (final x in d) {
      out.add(out.last + x);
    }
    return out;
  }
}

// Nominal record spacing on the strap that was checked (0.96143 s), and the
// slack allowed on the 913 steps of a window.
const double _recordSeconds = 0.96143;
const double _spanToleranceSeconds = 2.0;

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
/// inner[30] bit 7 set, consecutive record counters, a first-to-last span of
/// about 913 record periods (no time gap), the fixed prefix and a zero
/// trailer.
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
  return V24PackedOpticalWindow(
    markerCounter: first,
    normalized: normalized,
    scale: recoverV24PackedScale(normalized),
  );
}

/// The smallest integer scale g (1..[limit]) for which every
/// value × g / (2^23 - 1) is within [tolerance] of an integer, or null.
///
/// The default [limit], 2^20, is the largest possible difference between two
/// R11 samples (they stay within ±(2^19 - 1)). If every true difference shared
/// a common factor m, this would return the scale divided by m. With 149
/// differences that was never seen, but the result is a recovered value, not
/// a stored one.
int? recoverV24PackedScale(List<int> normalized,
    {int limit = 1 << 20, double tolerance = 0.1}) {
  final f = [for (final v in normalized) v / v24PackedFullScale];
  for (var g = 1; g <= limit; g++) {
    var ok = true;
    for (final x in f) {
      final z = x * g;
      if ((z - z.roundToDouble()).abs() >= tolerance) {
        ok = false;
        break;
      }
    }
    if (ok) return g;
  }
  return null;
}
