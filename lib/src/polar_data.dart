// Decoders for the history files a Polar wellness wearable (Loop, 360) keeps
// on its file system: sleep, nightly recovery, the daily summary, activity
// samples and the 24/7 automatic samples. Each takes a whole file's bytes and
// returns null for a file that is damaged or is not that file: nothing is
// guessed and nothing is half-filled.
//
// NOTHING HERE HAS MET HARDWARE. Fixtures are built from the field layout.
//
// WALL-CLOCK TIMES. Polar stores a time as the wearer's wall clock plus,
// usually, an offset from UTC in minutes ([PolarWall]). The epoch is only
// known when the offset is.

import 'pb_lite.dart';

/// File paths. Dates are `yyyyMMdd` in the device's local day.
const String kPolarUserRoot = '/U/0/';
String polarDayDir(String yyyymmdd) => '$kPolarUserRoot$yyyymmdd/';
String polarSleepPath(String d) => '${polarDayDir(d)}SLEEP/SLEEPRES.BPB';
String polarRechargePath(String d) => '${polarDayDir(d)}NR/NR.BPB';
String polarSummaryPath(String d) => '${polarDayDir(d)}DSUM/DSUM.BPB';
String polarActivityDir(String d) => '${polarDayDir(d)}ACT/';

/// The directory of 24/7 automatic-sample files; each file is
/// `AUTOS` + three digits + `.BPB`.
const String kPolarAutosDir = '/U/0/AUTOS/';
final RegExp kPolarAutosFile = RegExp(r'^AUTOS\d{3}\.BPB$');

/// An activity-sample file in a day's `ACT/` directory.
bool isPolarActivityFile(String name) => name.startsWith('ASAMPL');

/// A wall-clock time and, when the file carries it, the offset from UTC.
class PolarWall {
  final int year, month, day, hour, minute, second;

  /// Minutes east of UTC, or null when the file did not say.
  final int? tzMinutes;
  const PolarWall(this.year, this.month, this.day, this.hour, this.minute,
      this.second, this.tzMinutes);

  /// Seconds since the Unix epoch, or null when the offset is unknown.
  int? get epochSec => tzMinutes == null
      ? null
      : DateTime.utc(year, month, day, hour, minute, second)
              .millisecondsSinceEpoch ~/
          1000 -
          tzMinutes! * 60;

  /// `yyyyMMdd` of the wall-clock date.
  String get dayKey =>
      '${year.toString().padLeft(4, '0')}${month.toString().padLeft(2, '0')}'
      '${day.toString().padLeft(2, '0')}';

  @override
  String toString() => 'PolarWall($year-$month-$day $hour:$minute:$second'
      '${tzMinutes == null ? '' : ' tz$tzMinutes'})';
}

// ── shared sub-messages ─────────────────────────────────────────────────────

({int y, int m, int d})? _date(List<int>? b) {
  if (b == null) return null;
  final f = pbFields(b);
  if (f == null) return null;
  int? y, m, d;
  for (final x in f) {
    if (x.wire != 0) continue;
    switch (x.field) {
      case 1:
        y = x.value;
      case 2:
        m = x.value;
      case 3:
        d = x.value;
    }
  }
  if (y == null || m == null || d == null) return null;
  if (y < 2000 || y > 2200 || m < 1 || m > 12 || d < 1 || d > 31) return null;
  // A day that is not in its month (31 February) is damage, not a date.
  final real = DateTime.utc(y, m, d);
  if (real.month != m || real.day != d) return null;
  return (y: y, m: m, d: d);
}

({int h, int mi, int s})? _time(List<int>? b) {
  if (b == null) return null;
  final f = pbFields(b);
  if (f == null) return null;
  int? h, mi, s;
  for (final x in f) {
    if (x.wire != 0) continue;
    switch (x.field) {
      case 1:
        h = x.value;
      case 2:
        mi = x.value;
      case 3:
        s = x.value;
    }
  }
  if (h == null || mi == null || s == null) return null;
  if (h > 23 || mi > 59 || s > 59) return null;
  return (h: h, mi: mi, s: s);
}

/// PbLocalDateTime and PbSystemDateTime share fields 1 (date), 2 (time); the
/// local one adds the offset in field 4.
PolarWall? _wall(List<int>? b) {
  if (b == null) return null;
  final f = pbFields(b);
  if (f == null) return null;
  List<int>? dateB, timeB;
  int? tz;
  for (final x in f) {
    if (x.field == 1 && x.wire == 2) dateB = x.bytes;
    if (x.field == 2 && x.wire == 2) timeB = x.bytes;
    if (x.field == 4 && x.wire == 0) tz = x.int32;
  }
  final d = _date(dateB), t = _time(timeB);
  if (d == null || t == null) return null;
  if (tz != null && (tz < -720 || tz > 840)) tz = null;
  return PolarWall(d.y, d.m, d.d, t.h, t.mi, t.s, tz);
}

int? _durationSeconds(List<int>? b) {
  if (b == null) return null;
  final f = pbFields(b);
  if (f == null) return null;
  var s = 0;
  for (final x in f) {
    if (x.wire != 0) continue;
    switch (x.field) {
      case 1:
        s += x.value * 3600;
      case 2:
        s += x.value * 60;
      case 3:
        s += x.value;
      case 4:
        s += x.value ~/ 1000;
    }
  }
  return s;
}

List<int>? _sub(List<PbField> f, int field) {
  for (final x in f) {
    if (x.field == field && x.wire == 2) return x.bytes;
  }
  return null;
}

int? _int(List<PbField> f, int field) {
  for (final x in f) {
    if (x.field == field && x.wire == 0) return x.int32;
  }
  return null;
}

// ── sleep ───────────────────────────────────────────────────────────────────

/// A sleep/wake state as the device reports it.
enum PolarSleepState { unknown, wake, rem, nonRem12, nonRem3 }

PolarSleepState _sleepState(int v) {
  switch (v) {
    case -2:
      return PolarSleepState.wake;
    case -3:
      return PolarSleepState.rem;
    case -5:
      return PolarSleepState.nonRem12;
    case -6:
      return PolarSleepState.nonRem3;
    default:
      return PolarSleepState.unknown;
  }
}

/// One state change: from [secondsFromStart] the wearer is in [state], until
/// the next phase (or the end of the night).
class PolarSleepPhase {
  final int secondsFromStart;
  final PolarSleepState state;
  const PolarSleepPhase(this.secondsFromStart, this.state);
}

/// One night, `SLEEPRES.BPB`.
class PolarSleep {
  final PolarWall start;
  final PolarWall end;
  final int goalMinutes;
  final List<PolarSleepPhase> phases;
  const PolarSleep(this.start, this.end, this.goalMinutes, this.phases);
}

PolarSleep? parsePolarSleep(List<int> bytes) {
  final f = pbFields(bytes);
  if (f == null) return null;
  final start = _wall(_sub(f, 1));
  final end = _wall(_sub(f, 2));
  if (start == null || end == null) return null;
  final phases = <PolarSleepPhase>[];
  for (final x in f) {
    if (x.field != 5 || x.wire != 2) continue;
    final pf = pbFields(x.bytes!);
    if (pf == null) return null;
    final secs = _int(pf, 1);
    final st = _int(pf, 2);
    if (secs == null || st == null || secs < 0) return null;
    phases.add(PolarSleepPhase(secs, _sleepState(st)));
  }
  // A night whose phases run backwards is damaged, not a night.
  for (var i = 1; i < phases.length; i++) {
    if (phases[i].secondsFromStart < phases[i - 1].secondsFromStart) {
      return null;
    }
  }
  return PolarSleep(start, end, _int(f, 4) ?? 0, phases);
}

// ── nightly recovery ────────────────────────────────────────────────────────

/// `NR.BPB`: the device's own recovery numbers. Every value is the device's,
/// never ours, and any may be absent.
class PolarNightlyRecovery {
  final double? ansStatus;
  final int? recoveryIndicator;
  final int? ansRate;
  final int? meanRri; // ms
  final int? meanRmssd; // ms
  final int? meanRespirationInterval; // ms
  final int? baselineRri;
  final int? baselineRmssd;
  final String? sleepResultDate; // yyyyMMdd
  const PolarNightlyRecovery({
    this.ansStatus,
    this.recoveryIndicator,
    this.ansRate,
    this.meanRri,
    this.meanRmssd,
    this.meanRespirationInterval,
    this.baselineRri,
    this.baselineRmssd,
    this.sleepResultDate,
  });
}

PolarNightlyRecovery? parsePolarNightlyRecovery(List<int> bytes) {
  final f = pbFields(bytes);
  if (f == null) return null;
  double? ans;
  for (final x in f) {
    if (x.field == 3 && x.wire == 5) ans = x.float32;
  }
  final d = _date(_sub(f, 20));
  // Present but undecodable is damage; only an absent field is absent.
  if (_sub(f, 20) != null && d == null) return null;
  return PolarNightlyRecovery(
    ansStatus: ans,
    recoveryIndicator: _int(f, 4),
    ansRate: _int(f, 6),
    meanRri: _int(f, 8),
    meanRmssd: _int(f, 9),
    meanRespirationInterval: _int(f, 10),
    baselineRri: _int(f, 11),
    baselineRmssd: _int(f, 13),
    sleepResultDate: d == null
        ? null
        : '${d.y}${d.m.toString().padLeft(2, '0')}'
            '${d.d.toString().padLeft(2, '0')}',
  );
}

// ── daily summary ───────────────────────────────────────────────────────────

/// `DSUM.BPB`.
class PolarDailySummary {
  final String date; // yyyyMMdd
  final int? steps;
  final int? activityKcal;
  final int? trainingKcal;
  final int? bmrKcal;
  final double? distanceM;

  /// Seconds per activity class, null if the file had none.
  final int? secondsNonWear;
  final int? secondsSleep;
  final int? secondsSedentary;
  const PolarDailySummary({
    required this.date,
    this.steps,
    this.activityKcal,
    this.trainingKcal,
    this.bmrKcal,
    this.distanceM,
    this.secondsNonWear,
    this.secondsSleep,
    this.secondsSedentary,
  });
}

PolarDailySummary? parsePolarDailySummary(List<int> bytes) {
  final f = pbFields(bytes);
  if (f == null) return null;
  final d = _date(_sub(f, 1));
  if (d == null) return null;
  double? dist;
  for (final x in f) {
    if (x.field == 8 && x.wire == 5) dist = x.float32;
  }
  int? nonWear, sleep, sedentary;
  final times = _sub(f, 7);
  if (times != null) {
    final tf = pbFields(times);
    if (tf == null) return null;
    nonWear = _durationSeconds(_sub(tf, 1));
    sleep = _durationSeconds(_sub(tf, 2));
    sedentary = _durationSeconds(_sub(tf, 3));
    if ((_sub(tf, 1) != null && nonWear == null) ||
        (_sub(tf, 2) != null && sleep == null) ||
        (_sub(tf, 3) != null && sedentary == null)) {
      return null;
    }
  }
  return PolarDailySummary(
    date: '${d.y}${d.m.toString().padLeft(2, '0')}'
        '${d.d.toString().padLeft(2, '0')}',
    steps: _int(f, 2),
    activityKcal: _int(f, 3),
    trainingKcal: _int(f, 4),
    bmrKcal: _int(f, 5),
    distanceM: dist,
    secondsNonWear: nonWear,
    secondsSleep: sleep,
    secondsSedentary: sedentary,
  );
}

// ── activity samples ────────────────────────────────────────────────────────

/// `ASAMPL*.BPB`: per-interval step counts and MET values from [start].
class PolarActivitySamples {
  final PolarWall start;
  final int stepsIntervalSec;
  final int metIntervalSec;
  final List<int> steps;
  final List<double> mets;
  const PolarActivitySamples(
      this.start, this.stepsIntervalSec, this.metIntervalSec, this.steps,
      this.mets);
}

PolarActivitySamples? parsePolarActivitySamples(List<int> bytes) {
  final f = pbFields(bytes);
  if (f == null) return null;
  final start = _wall(_sub(f, 1));
  final met = _durationSeconds(_sub(f, 2));
  final stp = _durationSeconds(_sub(f, 3));
  if (start == null || met == null || stp == null || met <= 0 || stp <= 0) {
    return null;
  }
  final steps = pbVarints(f.where((x) => x.field == 5));
  final mets = pbFloats(f.where((x) => x.field == 4));
  if (steps == null || mets == null) return null;
  return PolarActivitySamples(start, stp, met, steps, mets);
}

// ── 24/7 automatic samples ──────────────────────────────────────────────────

/// What made the device take a run of heart-rate samples.
enum PolarHrTrigger { highActivity, lowActivity, timed, manual, unknown }

PolarHrTrigger _trigger(int v) {
  switch (v) {
    case 1:
      return PolarHrTrigger.highActivity;
    case 2:
      return PolarHrTrigger.lowActivity;
    case 3:
      return PolarHrTrigger.timed;
    case 4:
      return PolarHrTrigger.manual;
    default:
      return PolarHrTrigger.unknown;
  }
}

/// A run of heart-rate values that begins at [secondsOfDay] on the file's day.
class PolarHrRun {
  final PolarHrTrigger trigger;
  final int secondsOfDay;
  final List<int> bpm;
  const PolarHrRun(this.trigger, this.secondsOfDay, this.bpm);
}

/// A run of pulse-to-pulse intervals, already summed out of the file's delta
/// coding: [intervalsMs] are consecutive durations, not timestamps.
class PolarPpiRun {
  final int secondsOfDay;
  final List<int> intervalsMs;
  final List<int> errorMs;
  final List<int> status;
  const PolarPpiRun(
      this.secondsOfDay, this.intervalsMs, this.errorMs, this.status);
}

/// One `AUTOSnnn.BPB`: a day of runs.
class PolarAutoSamples {
  final String day; // yyyyMMdd
  final List<PolarHrRun> hr;
  final List<PolarPpiRun> ppi;
  const PolarAutoSamples(this.day, this.hr, this.ppi);
}

PolarAutoSamples? parsePolarAutoSamples(List<int> bytes) {
  final f = pbFields(bytes);
  if (f == null) return null;
  final d = _date(_sub(f, 1));
  if (d == null) return null;
  final hr = <PolarHrRun>[];
  final ppi = <PolarPpiRun>[];
  for (final x in f) {
    if (x.field == 2 && x.wire == 2) {
      final rf = pbFields(x.bytes!);
      if (rf == null) return null;
      final t = _time(_sub(rf, 2));
      final trig = _int(rf, 1);
      if (t == null || trig == null) return null;
      final bpm = pbVarints(rf.where((y) => y.field == 3));
      if (bpm == null) return null;
      hr.add(PolarHrRun(_trigger(trig), t.h * 3600 + t.mi * 60 + t.s, bpm));
    } else if (x.field == 3 && x.wire == 2) {
      final rf = pbFields(x.bytes!);
      if (rf == null) return null;
      final t = _time(_sub(rf, 2));
      final p = _sub(rf, 3);
      if (p == null) continue; // a recording with no beats
      if (t == null) return null; // beats with no usable time: damaged
      final pf = pbFields(p);
      if (pf == null) return null;
      final deltas = pbVarints(pf.where((y) => y.field == 1));
      final errs = pbVarints(pf.where((y) => y.field == 2));
      final status = pbVarints(pf.where((y) => y.field == 3));
      if (deltas == null || errs == null || status == null) return null;
      // Delta coded: each value is the running sum of the deltas (zigzag).
      int zz(int v) => (v >>> 1) ^ -(v & 1);
      var acc = 0;
      final iv = <int>[for (final v in deltas) acc += zz(v)];
      var eacc = 0;
      final er = <int>[for (final v in errs) eacc += zz(v)];
      ppi.add(PolarPpiRun(t.h * 3600 + t.mi * 60 + t.s, iv, er, status));
    }
  }
  return PolarAutoSamples(
    '${d.y}${d.m.toString().padLeft(2, '0')}${d.d.toString().padLeft(2, '0')}',
    hr,
    ppi,
  );
}
