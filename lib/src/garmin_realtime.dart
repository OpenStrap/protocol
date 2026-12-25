// A Garmin watch's live services: heart rate, beat-to-beat intervals and packed
// acceleration, each on its own multi-link handle (`garmin.dart`). This file
// decodes a handle's payload.
//
// NOTHING HERE HAS MET HARDWARE. Anything short, out of range or the wrong
// length is null, never a made-up value.

/// Realtime service codes registered on the multi-link channel.
const int kGarminServiceRealtimeHr = 6;
const int kGarminServiceRealtimeHrv = 12;
const int kGarminServiceRealtimeAccel = 16;

/// Payload that opens the realtime accelerometer stream.
const List<int> kGarminRealtimeAccelStart = [0x01];

/// bpm sits at byte 1. Null when the frame is too short or the value is
/// outside a plausible human range.
int? parseGarminRealtimeHr(List<int> b) {
  if (b.length < 2) return null;
  final bpm = b[1];
  if (bpm < 25 || bpm > 230) return null;
  return bpm;
}

/// One beat-to-beat interval: `ms:u16` little-endian at byte 0.
/// Null when the frame is too short or the interval is implausible.
int? parseGarminRealtimeRr(List<int> b) {
  if (b.length < 2) return null;
  final ms = b[0] | (b[1] << 8);
  if (ms < 273 || ms > 2400) return null;
  return ms;
}

/// Nine signed 12-bit axis values packed two per three bytes, starting at
/// byte 2, in x,y,z order — three triples, each divided by 256 to get g.
/// Null unless the frame is exactly 16 bytes.
List<(double, double, double)>? parseGarminRealtimeAccel(List<int> b) {
  if (b.length != 16) return null;
  final raw = <int>[];
  for (var i = 0; i < 9; i++) {
    final base = 2 + (i ~/ 2) * 3;
    final v = i.isEven
        ? b[base] | ((b[base + 1] & 0x0F) << 8)
        : (b[base + 1] >> 4) | (b[base + 2] << 4);
    raw.add(v & 0x800 != 0 ? v - 0x1000 : v);
  }
  return <(double, double, double)>[
    (raw[0] / 256, raw[1] / 256, raw[2] / 256),
    (raw[3] / 256, raw[4] / 256, raw[5] / 256),
    (raw[6] / 256, raw[7] / 256, raw[8] / 256),
  ];
}
