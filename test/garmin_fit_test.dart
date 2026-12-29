import 'dart:typed_data';

import 'package:openstrap_protocol/src/garmin_fit.dart';
import 'package:test/test.dart';

/// A tiny FIT writer for tests: definitions + data records, little-endian.
class FitWriter {
  final _recs = <int>[];

  void define(int local, int global, List<(int field, int size, int base)> f,
      {bool bigEndian = false}) {
    _recs.addAll([0x40 | local, 0, bigEndian ? 1 : 0]);
    _recs.addAll(bigEndian ? [global >> 8, global & 0xff] : [global & 0xff, global >> 8]);
    _recs.add(f.length);
    for (final (n, s, b) in f) {
      _recs.addAll([n, s, b]);
    }
  }

  void data(int local, List<int> bytes) => _recs.addAll([local, ...bytes]);
  void compressed(int local, int offset, List<int> bytes) =>
      _recs.addAll([0x80 | (local << 5) | (offset & 0x1f), ...bytes]);

  List<int> build() {
    final n = _recs.length;
    return [
      12, 0x20, 0x08, 0x08, n & 0xff, (n >> 8) & 0xff, 0, 0,
      ...'.FIT'.codeUnits, ..._recs, 0, 0,
    ];
  }
}

List<int> u16(int v) => [v & 0xff, v >> 8];
List<int> u32(int v) => [v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, v >> 24];
int fitTs(int unix) => unix - kFitEpochOffset;

void main() {
  final t0 = DateTime(2026, 10, 4, 8).millisecondsSinceEpoch ~/ 1000;

  test('rejects what is not FIT', () {
    expect(() => parseFit([1, 2, 3]), throwsFormatException);
    expect(() => parseFit([12, 0, 0, 0, 99, 0, 0, 0, ...'.FIT'.codeUnits]),
        throwsFormatException);
  });

  test('monitoring: full timestamp, then timestamp_16, HR and steps', () {
    final w = FitWriter()
      ..define(0, kFitMsgMonitoring, [(253, 4, 0x86), (5, 1, 0), (3, 4, 0x86), (27, 1, 2)])
      ..data(0, [...u32(fitTs(t0)), 6, ...u32(100), 62])
      ..define(1, kFitMsgMonitoring, [(26, 2, 0x84), (5, 1, 0), (3, 4, 0x86), (27, 1, 2)])
      ..data(1, [...u16((fitTs(t0) + 60) & 0xffff), 6, ...u32(250), 70])
      ..data(1, [...u16((fitTs(t0) + 120) & 0xffff), 1, ...u32(40), 0xff]);
    final m = parseFit(w.build());
    expect(fitMonitoringHr(m), [(t0, 62), (t0 + 60, 70)]);
    expect(fitDailySteps(m), {DateTime(2026, 10, 4): 290});
  });

  test('timestamp_16 counts from the last monitoring record, not a later spo2',
      () {
    final w = FitWriter()
      ..define(0, kFitMsgMonitoring, [(253, 4, 0x86), (27, 1, 2)])
      ..data(0, [...u32(fitTs(t0)), 62])
      ..define(1, kFitMsgSpo2Data, [(253, 4, 0x86), (0, 1, 2)])
      ..data(1, [...u32(fitTs(t0) + 200), 96])
      ..define(2, kFitMsgMonitoring, [(26, 2, 0x84), (27, 1, 2)])
      ..data(2, [...u16((fitTs(t0) + 180) & 0xffff), 70])
      ..data(2, [...u16((fitTs(t0) + 240) & 0xffff), 71]);
    expect(fitMonitoringHr(parseFit(w.build())),
        [(t0, 62), (t0 + 180, 70), (t0 + 240, 71)]);
  });

  test('a monitoring record with no time of its own does not move timestamp_16',
      () {
    final w = FitWriter()
      ..define(0, kFitMsgMonitoring, [(253, 4, 0x86), (27, 1, 2)])
      ..data(0, [...u32(fitTs(t0)), 62])
      ..define(1, kFitMsgSpo2Data, [(253, 4, 0x86), (0, 1, 2)])
      ..data(1, [...u32(fitTs(t0) + 200), 96])
      ..define(2, kFitMsgMonitoring, [(3, 4, 0x86)])
      ..data(2, u32(100))
      ..define(3, kFitMsgMonitoring, [(26, 2, 0x84), (27, 1, 2)])
      ..data(3, [...u16((fitTs(t0) + 180) & 0xffff), 70]);
    expect(fitMonitoringHr(parseFit(w.build())), [(t0, 62), (t0 + 180, 70)]);
  });

  test('an older timestamp_16 does not turn the running clock back', () {
    final base = fitTs(t0) & ~0x1f; // aligned
    final w = FitWriter()
      ..define(0, kFitMsgMonitoring, [(253, 4, 0x86), (27, 1, 2)])
      ..data(0, [...u32(base), 62])
      ..define(1, kFitMsgSpo2Data, [(253, 4, 0x86), (0, 1, 2)])
      ..data(1, [...u32(base + 200), 96])
      ..define(2, kFitMsgMonitoring, [(26, 2, 0x84), (27, 1, 2)])
      ..data(2, [...u16((base + 180) & 0xffff), 70])
      ..define(3, kFitMsgMonitoring, [(27, 1, 2)])
      ..compressed(3, (base + 230) & 0x1f, [71]);
    final t = base + kFitEpochOffset;
    expect(fitMonitoringHr(parseFit(w.build())),
        [(t, 62), (t + 180, 70), (t + 230, 71)]);
  });

  test('steps: activity type falls back to the low bits of field 24', () {
    final w = FitWriter()
      ..define(0, kFitMsgMonitoring, [(253, 4, 0x86), (3, 4, 0x86), (24, 1, 0x0d)])
      ..data(0, [...u32(fitTs(t0)), ...u32(321), 0x66]);
    expect(fitDailySteps(parseFit(w.build())), {DateTime(2026, 10, 4): 321});
  });

  test('compressed timestamps roll over every 32 s', () {
    final base = fitTs(t0) & ~0x1f; // aligned
    final w = FitWriter()
      ..define(0, kFitMsgMonitoring, [(253, 4, 0x86), (27, 1, 2)])
      ..data(0, [...u32(base + 30), 60])
      ..define(1, kFitMsgMonitoring, [(27, 1, 2)])
      ..compressed(1, 2, [61]); // offset 2 < 30 -> next 32-s window
    final hr = fitMonitoringHr(parseFit(w.build()));
    expect(hr.last.$1, base + 34 + kFitEpochOffset);
  });

  // Sleep level records at (seconds after t0, level), after a sleep-start
  // event at each of [starts].
  List<FitMessage> sleep(List<(int, int)> levels, {List<int> starts = const []}) {
    final w = FitWriter()
      ..define(0, kFitMsgSleepLevel, [(253, 4, 0x86), (0, 1, 0)])
      ..define(1, kFitMsgEvent, [(253, 4, 0x86), (0, 1, 0), (1, 1, 0)]);
    for (final sec in starts) {
      w.data(1, [...u32(fitTs(t0) + sec), 74, 0]);
    }
    for (final (sec, level) in levels) {
      w.data(0, [...u32(fitTs(t0) + sec), level]);
    }
    return parseFit(w.build());
  }

  test('a sleep level ends at its record; invalid values are absent', () {
    expect(
        fitSleepStages(sleep(
            [(1800, 2), (5400, 3), (7200, 4), (7500, 0xff), (7800, 1)],
            starts: [0])),
        [
          (t0, t0 + 1800, 'light'),
          (t0 + 1800, t0 + 5400, 'deep'),
          (t0 + 5400, t0 + 7200, 'rem'),
          (t0 + 7500, t0 + 7800, 'wake'),
        ]);
  });

  test('a sleep start is not capped, and does not hide a level at its time',
      () {
    expect(
        fitSleepStages(
            sleep([(3600, 2), (3660, 3), (3720, 3)], starts: [0, 3720])),
        [
          (t0, t0 + 3600, 'light'),
          (t0 + 3600, t0 + 3660, 'deep'),
          (t0 + 3660, t0 + 3720, 'deep'),
        ]);
  });

  test('nothing is placed before a sleep start that is the first record', () {
    expect(fitSleepStages(sleep([(0, 2), (60, 3)], starts: [0])),
        [(t0, t0 + 60, 'deep')]);
  });

  test('sleep level gaps are capped, not stretched across a hole', () {
    expect(fitSleepStages(sleep([(0, 3), (60, 2), (36000, 1)])), [
      (t0 - 60, t0, 'deep'),
      (t0, t0 + 60, 'light'),
      (t0 + 35700, t0 + 36000, 'wake'),
    ]);
  });

  test('a long stage among short ones leaves no hole before it', () {
    expect(
        fitSleepStages(sleep(
            [(600, 2), (1200, 3), (1800, 2), (2400, 4), (9000, 2)],
            starts: [0])).last,
        (t0 + 2400, t0 + 9000, 'light'));
  });

  test('a hole in a file of two records is not one long stage', () {
    expect(fitSleepStages(sleep([(0, 1), (36000, 2)])).last,
        (t0 + 36000 - 2 * 3600, t0 + 36000, 'light'));
  });

  test('an unknown level does not replace a valid one at the same time', () {
    expect(fitSleepStages(sleep([(0, 2), (0, 5)])), [(t0 - 60, t0, 'light')]);
  });

  test('a sleep start with no time of its own is not an onset', () {
    final w = FitWriter()
      ..define(0, kFitMsgSpo2Data, [(253, 4, 0x86), (0, 1, 2)])
      ..data(0, [...u32(fitTs(t0)), 96])
      ..define(1, kFitMsgEvent, [(0, 1, 0), (1, 1, 0)])
      ..data(1, [74, 0])
      ..define(2, kFitMsgSleepLevel, [(253, 4, 0x86), (0, 1, 0)])
      ..data(2, [...u32(fitTs(t0) + 3600), 2]);
    expect(fitSleepStages(parseFit(w.build())),
        [(t0 + 3540, t0 + 3600, 'light')]);
  });

  test('a sleep level with no time of its own is no stage and no boundary', () {
    final w = FitWriter()
      ..define(0, kFitMsgSpo2Data, [(253, 4, 0x86), (0, 1, 2)])
      ..data(0, [...u32(fitTs(t0)), 96])
      ..define(1, kFitMsgSleepLevel, [(0, 1, 0)])
      ..data(1, [2])
      ..define(2, kFitMsgSleepLevel, [(253, 4, 0x86), (0, 1, 0)])
      ..data(2, [...u32(fitTs(t0) + 3600), 3]);
    expect(fitSleepStages(parseFit(w.build())),
        [(t0 + 3540, t0 + 3600, 'deep')]);
  });

  test('duplicate sleep level timestamps do not shrink the cap', () {
    expect(fitSleepStages(sleep([(0, 3), (0, 3), (0, 3), (1800, 1)])), [
      (t0 - 60, t0, 'deep'),
      (t0, t0 + 1800, 'wake'),
    ]);
  });

  test('HRV summary, resting HR, SpO2, respiration, big-endian definitions',
      () {
    final w = FitWriter()
      ..define(0, kFitMsgHrvStatusSummary, [(253, 4, 0x86), (1, 2, 0x84)])
      ..data(0, [...u32(fitTs(t0)), ...u16(48 * 128)])
      ..define(1, kFitMsgMonitoringHrData, [(253, 4, 0x86), (1, 1, 2)])
      ..data(1, [...u32(fitTs(t0)), 51])
      ..define(2, kFitMsgSpo2Data, [(253, 4, 0x86), (0, 1, 2)], bigEndian: true)
      ..data(2, [...u32(fitTs(t0)).reversed, 96])
      ..define(3, kFitMsgRespirationRate, [(253, 4, 0x86), (0, 2, 0x83)])
      ..data(3, [...u32(fitTs(t0)), ...u16(1350)]);
    final m = parseFit(w.build());
    expect(fitHrvLastNight(m), [(t0, 48.0)]);
    expect(fitRestingHr(m), [(t0, 51)]);
    expect(fitSpo2(m), [(t0, 96)]);
    expect(fitRespiration(m), [(t0, 13.5)]);
  });

  test('a record that overruns the data is refused, not half-read', () {
    final good = (FitWriter()
          ..define(0, kFitMsgMonitoring, [(253, 4, 0x86)])
          ..data(0, u32(1)))
        .build();
    final bad = Uint8List.fromList(good)..[4] = good[4] - 2;
    expect(() => parseFit(bad), throwsFormatException);
  });

  test('a compressed record that overruns the data is refused too', () {
    final good = (FitWriter()
          ..define(0, kFitMsgMonitoring, [(253, 4, 0x86)])
          ..compressed(0, 1, u32(1)))
        .build();
    final bad = Uint8List.fromList(good)..[4] = good[4] - 2;
    expect(() => parseFit(bad), throwsFormatException);
  });

  test('a timestamp that is not a single integer is a FormatException', () {
    List<int> fit(int global, int field, int size, int base, List<int> bytes) =>
        (FitWriter()
              ..define(0, global, [(field, size, base)])
              ..data(0, bytes))
            .build();
    // 253 declared as uint32[2], float32 NaN, a whole float32 (1e9), and a
    // string; 26 as uint16[2].
    for (final f in [
      fit(kFitMsgMonitoring, 253, 8, 0x86, [...u32(fitTs(t0)), ...u32(1)]),
      fit(kFitMsgMonitoring, 253, 4, 0x88, [0x00, 0x00, 0xc0, 0x7f]),
      fit(kFitMsgMonitoring, 253, 4, 0x88, [0x28, 0x6b, 0x6e, 0x4e]),
      fit(kFitMsgMonitoring, 253, 4, 0x88, [0x00, 0x00, 0x80, 0x7f]),
      fit(kFitMsgMonitoring, 253, 4, 7, 'abc\x00'.codeUnits),
      fit(kFitMsgMonitoring, 26, 4, 0x84, [...u16(1), ...u16(2)]),
    ]) {
      expect(() => parseFit(f), throwsFormatException);
    }
  });

  test('a zero or negative last-night hrv is dropped', () {
    for (final v in [0, -128]) {
      final m = parseFit((FitWriter()
            ..define(0, kFitMsgHrvStatusSummary, [(253, 4, 0x86), (1, 2, 0x83)])
            ..data(0, [...u32(fitTs(t0)), v & 0xff, (v >> 8) & 0xff]))
          .build());
      expect(fitHrvLastNight(m), isEmpty);
    }
  });

  test('a float NaN or Inf in an integer field skips the sample, never throws',
      () {
    const nan = [0x00, 0x00, 0xc0, 0x7f], inf = [0x00, 0x00, 0x80, 0x7f];
    List<FitMessage> fit(int global, int field, List<int> bits) =>
        parseFit((FitWriter()
              ..define(0, global, [(253, 4, 0x86), (field, 4, 0x88)])
              ..data(0, [...u32(fitTs(t0)), ...bits]))
            .build());
    for (final bits in [nan, inf]) {
      expect(fitMonitoringHr(fit(kFitMsgMonitoring, 27, bits)), isEmpty);
      expect(fitDailySteps(fit(kFitMsgMonitoring, 3, bits)), isEmpty);
      expect(fitDailySteps(fit(kFitMsgMonitoring, 5, bits)), isEmpty);
      expect(fitSleepStages(fit(kFitMsgSleepLevel, 0, bits)), isEmpty);
      expect(fitRestingHr(fit(kFitMsgMonitoringHrData, 1, bits)), isEmpty);
      expect(fitSpo2(fit(kFitMsgSpo2Data, 0, bits)), isEmpty);
      expect(fitRespiration(fit(kFitMsgRespirationRate, 0, bits)), isEmpty);
      expect(fitHrvLastNight(fit(kFitMsgHrvStatusSummary, 1, bits)), isEmpty);
      expect(fitStress(fit(kFitMsgStressLevel, 0, bits)), isEmpty);
      expect(fitStress(fit(kFitMsgStressLevel, 1, bits)), isEmpty);
    }
    // Directly, since on the web `double.infinity is int` holds.
    for (final v in [double.infinity, double.negativeInfinity, double.nan]) {
      expect(FitMessage(0, {1: v}, null).int_(1), isNull);
    }
    // A float that holds a whole number still reads (72.0 = 0x42900000).
    expect(fitRestingHr(fit(kFitMsgMonitoringHrData, 1, [0, 0, 0x90, 0x42])),
        [(t0, 72)]);
  });

  test('resting HR treats 0 / implausible field 1 as absent', () {
    List<FitMessage> fit(int a, int b) => parseFit((FitWriter()
          ..define(0, kFitMsgMonitoringHrData,
              [(253, 4, 0x86), (1, 1, 2), (0, 1, 2)])
          ..data(0, [...u32(fitTs(t0)), a, b]))
        .build());
    expect(fitRestingHr(fit(0, 52)), [(t0, 52)]);
    expect(fitRestingHr(fit(250, 52)), [(t0, 52)]);
    expect(fitRestingHr(fit(0, 0)), isEmpty);
    expect(fitRestingHr(fit(48, 52)), [(t0, 48)]);
  });

  test('a zero resting HR is dropped', () {
    final m = parseFit((FitWriter()
          ..define(0, kFitMsgMonitoringHrData, [(253, 4, 0x86), (1, 1, 2)])
          ..data(0, [...u32(fitTs(t0)), 0]))
        .build());
    expect(fitRestingHr(m), isEmpty);
  });

  test('a stress sample whose own time is unreadable is dropped, not refiled',
      () {
    List<FitMessage> fit(List<(int, int, int)> f, List<int> bytes) =>
        parseFit((FitWriter()
              ..define(0, kFitMsgStressLevel, f)
              ..data(0, bytes))
            .build());
    // Field 1 NaN next to a good running timestamp and score.
    expect(
        fitStress(fit([(253, 4, 0x86), (0, 2, 0x83), (1, 4, 0x88)],
            [...u32(fitTs(t0)), ...u16(40), 0x00, 0x00, 0xc0, 0x7f])),
        isEmpty);
    // Field 1 sent as the uint32 invalid value.
    expect(
        fitStress(fit([(253, 4, 0x86), (0, 2, 0x83), (1, 4, 0x86)],
            [...u32(fitTs(t0)), ...u16(40), 0xff, 0xff, 0xff, 0xff])),
        isEmpty);
    // Field 1 declared float32 holding a whole number (1e9).
    expect(
        fitStress(fit([(253, 4, 0x86), (0, 2, 0x83), (1, 4, 0x88)],
            [...u32(fitTs(t0)), ...u16(40), 0x28, 0x6b, 0x6e, 0x4e])),
        isEmpty);
    // A good field 1 is the sample's own time.
    expect(
        fitStress(fit([(253, 4, 0x86), (0, 2, 0x83), (1, 4, 0x86)],
            [...u32(fitTs(t0)), ...u16(40), ...u32(fitTs(t0 + 60))])),
        [(t0 + 60, 40)]);
    // No field 1 at all: the running timestamp is the sample's time.
    expect(
        fitStress(fit([(253, 4, 0x86), (0, 2, 0x83)],
            [...u32(fitTs(t0)), ...u16(40)])),
        [(t0, 40)]);
  });
}
