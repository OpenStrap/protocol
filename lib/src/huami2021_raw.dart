// An Amazfit strap's finest-grained data: the per-second heart rate it stores,
// and the acceleration it only sends live.
//
// NOTHING HERE HAS MET HARDWARE. Every parser returns null or an empty list on
// input it cannot trust, never a value it invented.

import 'dart:typed_data';

/// Fetch types. [kHuami2021TypeSecondHr] is plain records; the other two are
/// zlib-compressed blocks, and a strap refuses the types its firmware lacks.
const int kHuami2021TypeSecondHrV1 = 0x4C;
const int kHuami2021TypeSecondHr = 0x55;
const int kHuami2021TypeSecondHrV2 = 0x57;

/// bpm outside this range means "no reading", 0 and 0xFF in particular.
const int _kMinBpm = 25;
const int _kMaxBpm = 230;

/// Earliest second a timestamp on this wire can mean (2020-01-01T00:00:00Z).
/// Anything below it is an unset or corrupted field, not a sample.
const int _kMinEpochSec = 1577836800;

/// Flat per-second heart rate: `n x [epochSec:u32][bpm:u8]`. A trailing
/// partial record is dropped, not padded.
List<(int, int)> parseHuami2021SecondHr(Uint8List b) {
  final out = <(int, int)>[];
  for (var i = 0; i + 5 <= b.length; i += 5) {
    final bd = ByteData.sublistView(b, i, i + 5);
    final sec = bd.getUint32(0, Endian.little);
    final bpm = b[i + 4];
    if (sec < _kMinEpochSec) continue;
    if (bpm < _kMinBpm || bpm > _kMaxBpm) continue;
    out.add((sec, bpm));
  }
  return out;
}

/// Block-per-second heart rate: repeated
/// `[startSec:u32][count:u16][count x bpm:u8]`, where sample k of a block is
/// at `startSec + k`. A block that runs past the end of the buffer stops the
/// walk and the earlier blocks are kept. The same second arriving twice keeps
/// the later value; the result is sorted by time.
List<(int, int)> parseHuami2021SecondHrBlocks(Uint8List b) {
  final bySecond = <int, int>{};
  var i = 0;
  while (i + 6 <= b.length) {
    final bd = ByteData.sublistView(b, i, i + 6);
    final start = bd.getUint32(0, Endian.little);
    final count = bd.getUint16(4, Endian.little);
    if (i + 6 + count > b.length) break;
    for (var k = 0; k < count; k++) {
      final sec = start + k;
      final bpm = b[i + 6 + k];
      if (sec < _kMinEpochSec) continue;
      if (bpm < _kMinBpm || bpm > _kMaxBpm) continue;
      bySecond[sec] = bpm;
    }
    i += 6 + count;
  }
  final out = bySecond.entries
      .map((e) => (e.key, e.value))
      .toList()
    ..sort((a, b) => a.$1.compareTo(b.$1));
  return out;
}

/// The live sensor stream: control writes and answers here, packets on the
/// data characteristic.
const String kHuami2021RawControlChar = '00000001-0000-3512-2118-0009af100700';
const String kHuami2021RawDataChar = '00000002-0000-3512-2118-0009af100700';

/// The control writes that start the stream, in order. The strap ends a run by
/// itself after a minute and has to be started again.
const List<List<int>> kHuami2021RawStart = [
  [0x01, 0x03, 0x19],
  [0x01, 0x03, 0x00, 0x00, 0x00, 0x19],
  [0x02],
];
const List<int> kHuami2021RawStop = [0x03];

/// Accelerometer counts per g, nominal: the strap's own scale is not
/// calibrated against gravity here.
const double kHuami2021CountsPerG = 4100;

/// The samples, in g, of one acceleration packet: `[0x00][index:u8]` then
/// `n x [x:i16][y:i16][z:i16]`. Null for the stream's other packet types
/// (optical, time) and for a body that is not whole samples.
List<(double, double, double)>? parseHuami2021RawAccel(List<int> b) {
  if (b.length < 8 || b[0] != 0 || (b.length - 2) % 6 != 0) return null;
  final d = ByteData.sublistView(Uint8List.fromList(b));
  double g(int at) => d.getInt16(at, Endian.little) / kHuami2021CountsPerG;
  return [
    for (var i = 2; i < b.length; i += 6) (g(i), g(i + 2), g(i + 4)),
  ];
}
