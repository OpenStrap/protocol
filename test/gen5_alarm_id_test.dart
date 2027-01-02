// GET_ALARM_TIME replies and the ALARM_SET event as a WHOOP 5.0 on firmware
// 50.43.1.0 sent them on 2 January 2027, around one alarm set for 08:59:00
// local (07:59:00 UTC) in alarm id 1 and then disabled. Every constant is a
// whole frame off the wire, header and both CRCs included.

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

const wake = 1798876740; // 2027-01-02 07:59:00 UTC

// Alarm ids 1, 2 and 6 read before the alarm was set.
const emptyId1 =
    'aa01200001002f81241c43a101040100000000000000000000000000000000000000000069f3fc55';
const emptyId2 =
    'aa01200001002f81241d43a20104020000000000000000000000000000000000000000003bf3e537';
const emptyId6 =
    'aa01200001002f81242143a6010406000000000000000000000000000000000000000000f06aa7d1';
// Alarm id 1 with the alarm armed, and id 2 read right after it.
const armedId1 =
    'aa01200001002f81244543a101040144ae386b00002f980000000000000000071e0000004a0b80a5';
const emptyId2WhileArmed =
    'aa01200001002f81244643a2010402000000000000000000000000000000000000000000320824ba';
// Alarm id 1 ten seconds after DISABLE_ALARM.
const disabledId1 =
    'aa01200001002f81246343a10104010000000000000000000000000000000000000000008f359505';
// The event the band sent when it took the alarm.
const alarmSetEvent =
    'aa01280001002de13042380048a7386b3d0a1800030144ae386b00002f980000000000000000071e0000000081efd9da';

Frame frame(String hex) {
  final f = parseFrame(hexToBytes(hex), profile: BandProfile.gen5)!;
  expect(f.decodable, isTrue);
  return f;
}

Map<String, dynamic> reply(String hex,
        {BandProfile profile = BandProfile.gen5}) =>
    parseCommandResponse(frame(hex).inner, profile: profile)!.decoded;

String innerHex(String hex) =>
    frame(hex).inner.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  test('the byte after the revision is the alarm id that was asked for', () {
    expect(reply(emptyId1)['alarm_id'], 1);
    expect(reply(emptyId2)['alarm_id'], 2);
    expect(reply(emptyId6)['alarm_id'], 6);
    expect(reply(armedId1)['alarm_id'], 1);
    expect(reply(emptyId2WhileArmed)['alarm_id'], 2);
    expect(reply(disabledId1)['alarm_id'], 1);
  });

  test('an id with no alarm reads epoch 0, and is not reported active', () {
    // Id 1 answered 01 in that byte with nothing set: read as a flag it said
    // "active" for an alarm that did not exist.
    for (final hex in [emptyId1, emptyId2, emptyId6, disabledId1]) {
      final r = reply(hex);
      expect(r['alarm_epoch'], 0);
      expect(r.containsKey('alarm_active'), isFalse);
    }
  });

  test('the armed id reads back the wake time', () {
    final r = reply(armedId1);
    expect(r['alarm_epoch'], wake);
    expect(r.containsKey('alarm_active'), isFalse);
    expect(reply(emptyId2WhileArmed)['alarm_epoch'], 0);
  });

  test('the armed reply is what SET_ALARM_TIME wrote', () {
    // [rev 4][id][u32 epoch][u16 subsec][12 B haptics]
    final sent = cmdSetAlarm(
        0, DateTime.fromMillisecondsSinceEpoch(wake * 1000, isUtc: true),
        profile: BandProfile.gen5);
    final written = parseFrame(sent, profile: BandProfile.gen5)!.inner;
    final got = frame(armedId1).inner;
    // Command inner: [type][seq][op][body]; reply inner:
    // [type][seq][op][req seq][result][body].
    expect(got.sublist(5, 25), written.sublist(3, 23));
  });

  test('a WHOOP 4 link keeps its reading of that byte: not checked there', () {
    final r = reply(armedId1, profile: BandProfile.gen4);
    expect(r['alarm_epoch'], wake);
    expect(r['alarm_active'], isTrue);
    expect(r.containsKey('alarm_id'), isFalse);
  });

  test('ALARM_SET (56) names the wake time one byte after the alarm id', () {
    final e =
        parseEvent(frame(alarmSetEvent).inner, profile: BandProfile.gen5)!;
    expect(e.eventId, EventId.strapDrivenAlarmSet);
    // [rev 3][id 1][u32 epoch]...
    expect(e.body.sublist(0, 2), [3, 1]);
    expect(
        alarmSetEventEpoch(innerHex(alarmSetEvent), profile: BandProfile.gen5),
        wake);
    // The event carries the alarm the GET reply reads back, from the id on.
    expect(e.body.sublist(1, 20), frame(armedId1).inner.sublist(6, 25));
  });

  test('read without the gen5 layout the same event gives no wake time', () {
    // [id][epoch:3] is not a plausible epoch.
    expect(alarmSetEventEpoch(innerHex(alarmSetEvent)), isNull);
  });

  test('a gen5 event 56 of another revision gives no wake time', () {
    final inner = frame(alarmSetEvent).inner;
    // Body starts after [type][seq][id u16][ts u32][subsec u16][len u16].
    inner[12] = 4;
    final hex = inner.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    expect(alarmSetEventEpoch(hex, profile: BandProfile.gen5), isNull);
  });
}
