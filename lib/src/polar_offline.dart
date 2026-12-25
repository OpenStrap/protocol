// What a Polar optical band records on its own memory: the control-point bytes
// that start and stop a recording, and the decoder of the `.REC` files it
// leaves. Files are listed, read and removed over PFTP (`polar_pftp.dart`).
//
// NOTHING HERE HAS MET HARDWARE. A file whose header does not read is null and
// a frame that does not read is skipped; nothing is filled in for either.

import 'dart:typed_data';

import 'polar_pftp.dart';
import 'polar_pmd.dart';

const int kPolarPmdMeasTypeAcc = 2;
const int kPolarPmdMeasTypeSkinTemp = 7;
const int kPolarPmdMeasTypeOfflineHr = 14;

const int kPolarPmdOpGetMeasurementStatus = 0x05;

/// 2000-01-01 UTC, the band's epoch, as a Unix second.
const int kPolarEpochOffsetSec = 946684800;

/// Setting ids of a settings block.
const int kPolarSettingSampleRate = 0;
const int kPolarSettingResolution = 1;
const int kPolarSettingRange = 2;
const int kPolarSettingRangeMilli = 3;
const int kPolarSettingChannels = 4;
const int kPolarSettingFactor = 5;

/// Bytes per value, by setting id.
const List<int> _settingSize = [2, 2, 2, 4, 1, 4, 16, 1, 1, 2, 4, 4, 1];

/// The control-point flag for "to memory" rather than "to the phone".
const int _offline = 0x80;

List<int> polarPmdOfflineSettingsRequest(int type) =>
    [kPolarPmdOpGetMeasurementSettings, _offline | type];

/// Start recording [type] to memory with [settings] (id to chosen value). The
/// factor is the band's to state, so it is never sent.
List<int> polarPmdOfflineStart(int type, [Map<int, int> settings = const {}]) {
  final out = [kPolarPmdOpRequestMeasurementStart, _offline | type];
  for (final id in settings.keys.toList()..sort()) {
    if (id == kPolarSettingFactor) continue;
    if (id < 0 || id > kPolarSettingChannels) {
      throw ArgumentError.value(id, 'settings', 'not a start setting');
    }
    out.addAll([id, 1]);
    for (var i = 0; i < _settingSize[id]; i++) {
      out.add((settings[id]! >> (8 * i)) & 0xFF);
    }
  }
  return out;
}

List<int> polarPmdOfflineStop(int type) => [kPolarPmdOpStopMeasurement, type];

List<int> polarPmdStatusRequest() => const [kPolarPmdOpGetMeasurementStatus];

/// The types a status reply says are being recorded to memory: one byte each,
/// type in the low 6 bits, state above it (1 to the phone, 2 to memory, 3 both).
Set<int> polarPmdOfflineActive(List<int> params) =>
    {for (final b in params) if (b & _offline != 0) b & 0x3F};

/// The measurement types the control point's READ value offers, or null when it
/// is not a feature reply.
Set<int>? polarPmdFeatures(List<int> value) {
  if (value.length < 2 || value[0] != kPolarPmdFeatureReadCode) return null;
  return {
    for (var t = 0; t < 16 && 1 + t ~/ 8 < value.length; t++)
      if (value[1 + t ~/ 8] & (1 << (t % 8)) != 0) t,
  };
}

/// Settings block: repeated `[id][count][count values]`. Null when cut short or
/// when an id is unknown, since the rest cannot be walked.
Map<int, List<int>>? parsePolarPmdSettings(List<int> b) {
  final out = <int, List<int>>{};
  for (var i = 0; i < b.length;) {
    if (i + 2 > b.length || b[i] >= _settingSize.length) return null;
    final values = out[b[i]] = [];
    final size = _settingSize[b[i]], count = b[i + 1];
    i += 2;
    if (i + size * count > b.length) return null;
    for (var n = 0; n < count; n++, i += size) {
      if (size <= 4) values.add(_uint(b, i, size));
    }
  }
  return out;
}

/// A REMOVE request for [path], framed like [pftpGetRequest].
Uint8List pftpRemoveRequest(String path) {
  final op = pftpOperation(kPftpCmdRemove, path);
  if (op.length > kPftpMaxHeaderLength) {
    throw const PftpException('request header too long');
  }
  return Uint8List.fromList(<int>[op.length & 0xFF, op.length >> 8, ...op]);
}

/// The measurement type in a recording's file name (`ACC0.REC`), or null for a
/// file that is not one of the four read here.
int? polarRecType(String fileName) => !fileName.endsWith('.REC')
    ? null
    : switch (fileName
        .substring(0, fileName.length - 4)
        .replaceAll(RegExp(r'\d'), '')) {
        'ACC' => kPolarPmdMeasTypeAcc,
        'PPI' => kPolarPmdMeasTypePpi,
        'SKINTEMP' => kPolarPmdMeasTypeSkinTemp,
        'HR' => kPolarPmdMeasTypeOfflineHr,
        _ => null,
      };

class PolarAccSample {
  /// Nanoseconds since the Unix epoch, on the band's clock.
  final int tsNs;
  final double xG, yG, zG;
  const PolarAccSample(
      {required this.tsNs,
      required this.xG,
      required this.yG,
      required this.zG});
}

/// One decoded recording file. Only the lists of its own [type] are filled, and
/// every time in it is on the band's clock.
class PolarRecording {
  final int type;
  final int startSec;

  /// One value a second, 0 where the band had no reading.
  final List<int> hr;

  /// When the last of [hr] was taken, or null when its frame carried no time.
  final int? hrEndNs;

  final List<PolarPpiSample> ppi;

  /// When each of [ppi] ended, null for one the band did not time.
  final List<int?> ppiEndNs;
  final List<PolarAccSample> acc;

  /// (Unix ns, degrees C).
  final List<(int, double)> skinTempC;

  /// The file holds more than was decoded: it ends inside a frame, or a frame
  /// was skipped.
  final bool incomplete;

  const PolarRecording({
    required this.type,
    required this.startSec,
    this.hr = const [],
    this.hrEndNs,
    this.ppi = const [],
    this.ppiEndNs = const [],
    this.acc = const [],
    this.skinTempC = const [],
    this.incomplete = false,
  });
}

const int _recMagic = 0x3D7C4C2B;
const int _epochNs = kPolarEpochOffsetSec * 1000000000;

/// Decode a recording file of measurement [type].
///
/// `[0][magic u32][version u32][u32][u32]["YYYY-MM-DD HH:MM:SS" + 1]`
/// `[n][settings n][s][security s][first frame size u16]`, then the frames, each
/// after the first behind its own u16 size. A frame is
/// `[type][last sample's time u64 ns][frame type][data]`.
///
/// Null when the header does not read or the file is encrypted.
PolarRecording? parsePolarRecording(List<int> bytes, int type) {
  final b = Uint8List.fromList(bytes);
  if (b.length < 38 || b[0] != 0 || _uint(b, 1, 4) != _recMagic) return null;
  final startSec = _startSec(String.fromCharCodes(b, 17, 36));
  if (startSec == null) return null;
  var at = 38 + b[37];
  if (at >= b.length) return null;
  final settings = parsePolarPmdSettings(b.sublist(38, at));
  if (settings == null) return null;
  final security = b[at++];
  if (at + security + 2 > b.length || (security != 0 && b[at] != 0)) {
    return null;
  }
  at += security;

  final rate = settings[kPolarSettingSampleRate]?.firstOrNull ?? 0;
  final factorBits = settings[kPolarSettingFactor]?.firstOrNull;
  final factor = factorBits == null ? 1.0 : _float(factorBits);

  final hr = <int>[];
  int? hrEndNs;
  final ppi = <PolarPpiSample>[];
  final ppiEndNs = <int?>[];
  final acc = <PolarAccSample>[];
  final temp = <(int, double)>[];
  var incomplete = false;
  // The frame before, unless it was skipped: its samples' time is not the next
  // frame's to spread over.
  int? prev;

  while (at < b.length) {
    final size = at + 2 > b.length ? 0 : _uint(b, at, 2);
    at += 2;
    if (size < 10 || at + size > b.length) {
      incomplete = true;
      break;
    }
    final f = Uint8List.sublistView(b, at, at + size);
    at += size;
    if (f[0] & 0x3F != type) {
      incomplete = true;
      // The values of a heart rate file are one a second with no time of their
      // own, so nothing after a hole can join the ones before it.
      if (type == kPolarPmdMeasTypeOfflineHr) break;
      continue;
    }
    final t = ByteData.sublistView(f).getUint64(1, Endian.little);
    final frameType = f[9];
    final data = Uint8List.sublistView(f, 10);
    switch (type) {
      case kPolarPmdMeasTypeOfflineHr:
        // Type 1 follows each value with its quality and a corrected value.
        final step = frameType == 0 ? 1 : 3;
        if (frameType > 1 || data.isEmpty || data.length % step != 0) {
          incomplete = true; // a hole, as above
          at = b.length;
          continue;
        }
        for (var i = 0; i < data.length; i += step) {
          hr.add(data[i]);
        }
        hrEndNs = t == 0 ? null : t + _epochNs;
      case kPolarPmdMeasTypePpi:
        final beats = parsePolarPmdPpiFrame(f);
        if (beats == null) {
          incomplete = true;
          continue;
        }
        final ends = List<int?>.filled(beats.length, null);
        if (t != 0) {
          var end = t + _epochNs;
          for (var i = beats.length - 1; i >= 0; i--) {
            ends[i] = end;
            end -= beats[i].ppiMs * 1000000;
          }
        }
        ppi.addAll(beats);
        ppiEndNs.addAll(ends);
      case kPolarPmdMeasTypeAcc:
        final g = _accG(frameType, data, factor);
        final times = g == null ? null : _times(g.length, t, prev, rate);
        if (g == null || times == null) {
          incomplete = true;
          if (rate != 0) prev = null;
          continue;
        }
        prev = t;
        for (final (i, s) in g.indexed) {
          acc.add(PolarAccSample(tsNs: times[i], xG: s[0], yG: s[1], zG: s[2]));
        }
      case kPolarPmdMeasTypeSkinTemp:
        final c = _celsius(frameType, data, factor);
        final times = c == null ? null : _times(c.length, t, prev, rate);
        if (c == null || times == null) {
          incomplete = true;
          if (rate != 0) prev = null;
          continue;
        }
        prev = t;
        for (final (i, v) in c.indexed) {
          if (v >= 5 && v <= 50) temp.add((times[i], v));
        }
    }
  }
  return PolarRecording(
    type: type,
    startSec: startSec,
    hr: hr,
    hrEndNs: hrEndNs,
    ppi: ppi,
    ppiEndNs: ppiEndNs,
    acc: acc,
    skinTempC: temp,
    incomplete: incomplete,
  );
}

int? _startSec(String s) {
  final m = RegExp(r'^(\d{4})-(\d\d)-(\d\d) (\d\d):(\d\d):(\d\d)$').firstMatch(s);
  if (m == null) return null;
  final v = [for (var i = 1; i <= 6; i++) int.parse(m[i]!)];
  final d = DateTime.utc(v[0], v[1], v[2], v[3], v[4], v[5]);
  // DateTime rolls a 13th month over instead of refusing it.
  return d.toIso8601String().startsWith(s.replaceFirst(' ', 'T'))
      ? d.millisecondsSinceEpoch ~/ 1000
      : null;
}

/// When each of a frame's [n] samples was taken (Unix ns), its last one being
/// at [t]: spread from the frame before ([prev]), or by the nominal [rate] for
/// the first frame and across a hole. Null when neither can place them.
List<int>? _times(int n, int t, int? prev, int rate) {
  if (n == 0 || t == 0) return null;
  final nominal = rate == 0 ? null : 1e9 / rate;
  final spread = prev == null || t <= prev ? null : (t - prev) / n;
  final step = spread != null && (nominal == null || spread <= 2 * nominal)
      ? spread
      : nominal;
  if (step == null) return null;
  return [
    for (var i = 0; i < n; i++) t + _epochNs - (step * (n - 1 - i)).round(),
  ];
}

/// Acceleration samples in g, or null for a frame type not read here.
List<List<double>>? _accG(int frameType, Uint8List d, double factor) {
  final width = frameType + 1; // raw types 0..2: 8, 16 and 24 bit milli-g
  final (rows, scale) = switch (frameType) {
    0 || 1 || 2 when d.isNotEmpty && d.length % (3 * width) == 0 => (
        [
          for (var i = 0; i < d.length; i += 3 * width)
            [for (var c = 0; c < 3; c++) _int(d, i + c * width, width)],
        ],
        0.001
      ),
    0x80 => (polarDeltaDecode(d, 3, 16), factor),
    0x81 => (polarDeltaDecode(d, 3, 16), factor / 1000),
    _ => (null, 0.0),
  };
  return rows == null
      ? null
      : [for (final r in rows) [for (final v in r) v * scale]];
}

/// Skin temperatures, or null for a frame type not read here.
List<double>? _celsius(int frameType, Uint8List d, double factor) =>
    switch (frameType) {
      0 when d.length % 4 == 0 => [
          for (var i = 0; i < d.length; i += 4) _float(_uint(d, i, 4)),
        ],
      // The deltas run over the values' bit patterns, not the values.
      0x80 => [
          for (final r in polarDeltaDecode(d, 1, 32) ?? const <List<int>>[])
            _float(r[0] & 0xFFFFFFFF) * factor,
        ],
      _ => null,
    };

/// The compressed frames' codec: one reference value per channel, [bits] wide
/// and signed, then blocks of `[delta width in bits][count][count samples]`
/// whose deltas are signed, channel by channel, and packed lowest bit first.
/// Null when cut short.
List<List<int>>? polarDeltaDecode(List<int> b, int channels, int bits) {
  final width = (bits + 7) ~/ 8;
  if (b.length < channels * width) return null;
  var last = [for (var c = 0; c < channels; c++) _int(b, c * width, width)];
  final out = [last];
  for (var i = channels * width; i < b.length;) {
    if (i + 2 > b.length) return null;
    final deltaBits = b[i], count = b[i + 1];
    i += 2;
    final size = (count * deltaBits * channels + 7) ~/ 8;
    if (deltaBits > 32 || i + size > b.length) return null;
    var bit = i * 8;
    int delta() {
      var v = 0;
      for (var k = 0; k < deltaBits; k++, bit++) {
        v |= ((b[bit >> 3] >> (bit & 7)) & 1) << k;
      }
      return v.toSigned(deltaBits == 0 ? 1 : deltaBits);
    }

    for (var n = 0; n < count; n++) {
      last = [for (final v in last) v + delta()];
      out.add(last);
    }
    i += size;
  }
  return out;
}

/// The mean of the samples in each Unix second.
Map<int, (double, double, double)> polarAccPerSecond(
    List<PolarAccSample> acc) {
  final sums = <int, List<double>>{};
  for (final s in acc) {
    final v = sums.putIfAbsent(s.tsNs ~/ 1000000000, () => [0, 0, 0, 0]);
    v[0] += s.xG;
    v[1] += s.yG;
    v[2] += s.zG;
    v[3]++;
  }
  return {
    for (final MapEntry(:key, value: v) in sums.entries)
      key: (v[0] / v[3], v[1] / v[3], v[2] / v[3]),
  };
}

int _uint(List<int> b, int at, int size) {
  var v = 0;
  for (var i = 0; i < size; i++) {
    v |= b[at + i] << (8 * i);
  }
  return v;
}

int _int(List<int> b, int at, int size) =>
    _uint(b, at, size).toSigned(8 * size);

double _float(int bits) => (ByteData(4)..setUint32(0, bits)).getFloat32(0);
