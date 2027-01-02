// Events 11, 12 and 43 as a WHOOP 5.0 on firmware 50.43.1.0 sent them: the
// inner packets, as the app stored them.

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

const up = '30e00b00111b376bae070000';
const down = '30c40c005714376b856b0000';
const reset = '30832b00269a366ba3500000';

void main() {
  test('gen5 names the three link events', () {
    final names = {
      up: 'BLE_CONNECTION_UP',
      down: 'BLE_CONNECTION_DOWN',
      reset: 'BLE_SYSTEM_RESET',
    };
    names.forEach((hex, name) {
      final e = parseEvent(hexToBytes(hex), profile: BandProfile.gen5)!;
      expect(e.name, name);
      expect(e.body, isEmpty);
      expect(e.decoded, isEmpty);
    });
    expect(parseEvent(hexToBytes(up), profile: BandProfile.gen5)!.eventId,
        EventId.bleConnectionUp);
    expect(parseEvent(hexToBytes(down), profile: BandProfile.gen5)!.tsEpoch,
        1798771799);
  });

  test('a WHOOP 4 link keeps them numeric: not checked there', () {
    expect(parseEvent(hexToBytes(up))!.name, 'EVENT_11');
    expect(parseEvent(hexToBytes(down))!.name, 'EVENT_12');
    expect(parseEvent(hexToBytes(reset))!.name, 'EVENT_43');
  });

  test('decodeFrame carries the name', () {
    final d = decodeFrame(Frame(hexToBytes(up), true, true),
        profile: BandProfile.gen5);
    expect(d.kind, 'event');
    expect(d.fields['event'], 'BLE_CONNECTION_UP');
    expect(d.fields['event_id'], 11);
  });
}
