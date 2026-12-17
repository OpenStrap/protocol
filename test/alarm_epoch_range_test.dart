import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

void main() {
  _u8Tests();
  final far = DateTime.fromMillisecondsSinceEpoch(5000000000000, isUtc: true);
  final neg = DateTime.fromMillisecondsSinceEpoch(-1, isUtc: true);

  test('alarm epochs outside u32 throw instead of wrapping', () {
    for (final when in [far, neg]) {
      expect(() => cmdSetAlarm(0, when), throwsArgumentError);
      expect(() => cmdSetAlarmRev1(1, when), throwsArgumentError);
      expect(() => alarmRev1Payload(when), throwsArgumentError);
    }
    expect(() => cmdSetClock(0, now: far), throwsArgumentError);
  });

  test('in-range alarm epoch still encodes', () {
    final when = DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true);
    expect(cmdSetAlarmRev1(1, when), isNotEmpty);
  });
}

void _u8Tests() {
  final when = DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true);
  test('alarm u8 params out of range throw instead of masking', () {
    expect(() => cmdRunAlarm(1, mode: 257), throwsArgumentError);
    expect(() => cmdRunAlarm(1, mode: -1), throwsArgumentError);
    expect(() => cmdDisableAlarm(1, revision: 257), throwsArgumentError);
    expect(() => cmdSetAlarm(1, when, hapticPattern: [300, ...List.filled(11, 0)]),
        throwsArgumentError);
    expect(cmdRunAlarm(1, mode: 255), isNotEmpty);
  });
}
