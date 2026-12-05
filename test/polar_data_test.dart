// The Polar wellness-file decoders.
//
// NOTHING HERE HAS MET HARDWARE. Fixtures are built from the field layout with
// a small encoder below, not captured off a device. They pin the decode; they
// do not prove a real device writes these files this way.

import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

List<int> _varint(int v) {
  final out = <int>[];
  while ((v & ~0x7F) != 0) {
    out.add((v & 0x7F) | 0x80);
    v >>>= 7;
  }
  out.add(v);
  return out;
}

List<int> _v(int f, int v) => [..._varint(f << 3), ..._varint(v)];
List<int> _m(int f, List<int> b) =>
    [..._varint((f << 3) | 2), ..._varint(b.length), ...b];
List<int> _f32(int f, double v) => [
      ..._varint((f << 3) | 5),
      ...(ByteData(4)..setFloat32(0, v, Endian.little)).buffer.asUint8List(),
    ];
List<int> _packed(int f, List<int> vs) =>
    _m(f, [for (final v in vs) ..._varint(v)]);

List<int> _date(int y, int m, int d) => [..._v(1, y), ..._v(2, m), ..._v(3, d)];
List<int> _time(int h, int mi, int s) =>
    [..._v(1, h), ..._v(2, mi), ..._v(3, s)];
List<int> _local(int y, int mo, int d, int h, int mi, int s, int? tz) => [
      ..._m(1, _date(y, mo, d)),
      ..._m(2, _time(h, mi, s)),
      ..._v(3, 0),
      if (tz != null) ..._v(4, tz),
    ];
List<int> _dur(int h, int m, int s) => [..._v(1, h), ..._v(2, m), ..._v(3, s)];
int _zz(int n) => (n << 1) ^ (n >> 63);

void main() {
  group('sleep', () {
    test('decodes start, end, goal and phases incl. negative states', () {
      final b = [
        ..._m(1, _local(2026, 12, 4, 23, 10, 0, 330)),
        ..._m(2, _local(2026, 12, 5, 6, 40, 0, 330)),
        ..._v(4, 480),
        ..._m(5, [..._v(1, 0), ..._v(2, -5)]),
        ..._m(5, [..._v(1, 1800), ..._v(2, -6)]),
        ..._m(5, [..._v(1, 5400), ..._v(2, -3)]),
        ..._m(5, [..._v(1, 6000), ..._v(2, -2)]),
      ];
      final s = parsePolarSleep(b)!;
      expect(s.goalMinutes, 480);
      expect(s.phases.map((p) => p.state), [
        PolarSleepState.nonRem12,
        PolarSleepState.nonRem3,
        PolarSleepState.rem,
        PolarSleepState.wake,
      ]);
      expect(s.phases.map((p) => p.secondsFromStart), [0, 1800, 5400, 6000]);
      // 23:10 at +05:30 is 17:40 UTC
      expect(s.start.epochSec,
          DateTime.utc(2026, 12, 4, 17, 40).millisecondsSinceEpoch ~/ 1000);
      expect(s.end.dayKey, '20261205');
    });

    test('phases running backwards are refused', () {
      final b = [
        ..._m(1, _local(2026, 12, 4, 23, 0, 0, 0)),
        ..._m(2, _local(2026, 12, 5, 6, 0, 0, 0)),
        ..._m(5, [..._v(1, 900), ..._v(2, -2)]),
        ..._m(5, [..._v(1, 100), ..._v(2, -3)]),
      ];
      expect(parsePolarSleep(b), isNull);
    });

    test('a missing offset leaves the epoch unknown, not zero', () {
      final b = [
        ..._m(1, _local(2026, 12, 4, 23, 0, 0, null)),
        ..._m(2, _local(2026, 12, 5, 6, 0, 0, null)),
      ];
      expect(parsePolarSleep(b)!.start.epochSec, isNull);
    });

    test('garbage and an implausible date decode to null', () {
      expect(parsePolarSleep([0xFF, 0xFF]), isNull);
      expect(parsePolarSleep([]), isNull);
      final b = [
        ..._m(1, _local(1970, 1, 1, 0, 0, 0, 0)),
        ..._m(2, _local(1970, 1, 1, 8, 0, 0, 0)),
      ];
      expect(parsePolarSleep(b), isNull);
    });
  });

  test('nightly recovery keeps what is present and nothing else', () {
    final b = [
      ..._f32(3, 1.5),
      ..._v(4, 4),
      ..._v(8, 980),
      ..._v(9, 55),
      ..._v(13, 48),
      ..._m(20, _date(2026, 12, 5)),
    ];
    final r = parsePolarNightlyRecovery(b)!;
    expect(r.ansStatus, 1.5);
    expect(r.recoveryIndicator, 4);
    expect(r.meanRmssd, 55);
    expect(r.baselineRmssd, 48);
    expect(r.ansRate, isNull); // not in the file, not 0
    expect(r.sleepResultDate, '20261205');
  });

  test('daily summary decodes counts and class times', () {
    final b = [
      ..._m(1, _date(2026, 12, 5)),
      ..._v(2, 8421),
      ..._v(3, 310),
      ..._v(5, 1650),
      ..._f32(8, 6123.5),
      ..._m(7, [
        ..._m(1, _dur(1, 0, 0)),
        ..._m(2, _dur(7, 30, 0)),
        ..._m(3, _dur(9, 0, 30)),
      ]),
    ];
    final d = parsePolarDailySummary(b)!;
    expect(d.date, '20261205');
    expect(d.steps, 8421);
    expect(d.bmrKcal, 1650);
    expect(d.trainingKcal, isNull);
    expect(d.distanceM, 6123.5);
    expect(d.secondsNonWear, 3600);
    expect(d.secondsSleep, 27000);
    expect(d.secondsSedentary, 32430);
    expect(parsePolarDailySummary([..._v(2, 5)]), isNull); // no date
  });

  test('activity samples: packed steps, float mets, intervals', () {
    final b = [
      ..._m(1, _local(2026, 12, 5, 0, 0, 0, 330)),
      ..._m(2, [..._v(3, 30)]),
      ..._m(3, [..._v(2, 1)]),
      ..._f32(4, 1.0),
      ..._f32(4, 2.5),
      ..._packed(5, [0, 12, 40]),
    ];
    final a = parsePolarActivitySamples(b)!;
    expect(a.metIntervalSec, 30);
    expect(a.stepsIntervalSec, 60);
    expect(a.steps, [0, 12, 40]);
    expect(a.mets, [1.0, 2.5]);
  });

  test('activity samples with a zero interval are refused', () {
    final b = [
      ..._m(1, _local(2026, 12, 5, 0, 0, 0, 0)),
      ..._m(2, <int>[]),
      ..._m(3, [..._v(2, 1)]),
    ];
    expect(parsePolarActivitySamples(b), isNull);
  });

  test('24/7 samples: hr runs and delta-coded intervals', () {
    final hr = [
      ..._v(1, 3),
      ..._m(2, _time(10, 5, 0)),
      ..._packed(3, [61, 62, 64]),
    ];
    final ppiBody = [
      ..._packed(1, [_zz(800), _zz(10), _zz(-20)]),
      ..._packed(2, [_zz(20), _zz(0), _zz(5)]),
      ..._packed(3, [0, 0, 1]),
    ];
    final b = [
      ..._m(1, _date(2026, 12, 5)),
      ..._m(2, hr),
      ..._m(3, [..._v(1, 1), ..._m(2, _time(3, 0, 0)), ..._m(3, ppiBody)]),
    ];
    final s = parsePolarAutoSamples(b)!;
    expect(s.day, '20261205');
    expect(s.hr.single.trigger, PolarHrTrigger.timed);
    expect(s.hr.single.secondsOfDay, 10 * 3600 + 5 * 60);
    expect(s.hr.single.bpm, [61, 62, 64]);
    // running sums: 800, 810, 790
    expect(s.ppi.single.intervalsMs, [800, 810, 790]);
    expect(s.ppi.single.errorMs, [20, 20, 25]);
    expect(s.ppi.single.status, [0, 0, 1]);
    expect(s.ppi.single.secondsOfDay, 3 * 3600);
  });

  test('a damaged 24/7 file is null, not a partial day', () {
    final good = [
      ..._m(1, _date(2026, 12, 5)),
      ..._m(2, [..._v(1, 3), ..._m(2, _time(1, 0, 0)), ..._packed(3, [60])]),
    ];
    expect(parsePolarAutoSamples(good), isNotNull);
    expect(parsePolarAutoSamples(good.sublist(0, good.length - 2)), isNull);
  });

  test('file names and paths', () {
    expect(polarSleepPath('20261205'), '/U/0/20261205/SLEEP/SLEEPRES.BPB');
    expect(polarRechargePath('20261205'), '/U/0/20261205/NR/NR.BPB');
    expect(polarSummaryPath('20261205'), '/U/0/20261205/DSUM/DSUM.BPB');
    expect(kPolarAutosFile.hasMatch('AUTOS007.BPB'), isTrue);
    expect(kPolarAutosFile.hasMatch('AUTOS7.BPB'), isFalse);
    expect(isPolarActivityFile('ASAMPL0.BPB'), isTrue);
  });

  group('damage is damage, not absence', () {
    test('a day that is not in its month is rejected', () {
      expect(parsePolarDailySummary([..._m(1, _date(2026, 2, 31)), ..._v(2, 100)]),
          isNull);
      expect(parsePolarDailySummary([..._m(1, _date(2026, 2, 28)), ..._v(2, 100)]),
          isNotNull);
    });

    test('a recovery date that is present but impossible rejects the file', () {
      expect(parsePolarNightlyRecovery([..._v(4, 3), ..._m(20, _date(2026, 4, 31))]),
          isNull);
      expect(parsePolarNightlyRecovery([..._v(4, 3)]), isNotNull);
    });

    test('a class time that is present but damaged rejects the summary', () {
      final bad = [..._m(1, _date(2026, 12, 5)), ..._m(7, [..._m(2, [0x08])])];
      expect(parsePolarDailySummary(bad), isNull);
    });

    test('a PPI run with beats but no time rejects the file', () {
      final ppiBody = [..._packed(1, [2]), ..._packed(2, [0]), ..._packed(3, [0])];
      final b = [
        ..._m(1, _date(2026, 12, 5)),
        ..._m(3, [..._v(1, 1), ..._m(3, ppiBody)]),
      ];
      expect(parsePolarAutoSamples(b), isNull);
      // no beats at all is a recording with nothing in it, which is fine
      expect(
          parsePolarAutoSamples(
              [..._m(1, _date(2026, 12, 5)), ..._m(3, _v(1, 1))]),
          isNotNull);
    });
  });
}
