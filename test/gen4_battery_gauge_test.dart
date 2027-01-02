// WHOOP 4 event 63 — the battery-gauge report. The body is SYNTHETIC: a
// different value in every field, to pin offsets, widths and byte order.

import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

void main() {
  final body = Uint8List.fromList([
    1, // always 1
    0x9c, 0xff, // current -100
    0x38, 0xff, // average current -200
    0xa0, 0x0f, // 4000 mV
    0x2c, 0x01, // temperature 300
    0x07, 0x02, // counter 519
    0xe8, 0x03, // charge left 1000
    0xd4, 0x03, // full capacity 980
    11, 5, 0x02, 0x01, // to empty: 11 min, 5 h, 258 days
    22, 3, 0x01, 0x00, // to full: 22 min, 3 h, 1 day
    0x0c, 0x27, 0x01, 0x00, // charger input 0x1270c
    0, // always 0
  ]);

  Uint8List change(Map<int, int> bytes) {
    final b = Uint8List.fromList(body);
    bytes.forEach((k, v) => b[k] = v);
    return b;
  }

  test('every field comes from its own offset at full width', () {
    final r = parseGen4BatteryGaugeEvent(body)!;
    expect(r.currentRaw, -100);
    expect(r.averageCurrentRaw, -200);
    expect(r.millivolts, 4000);
    expect(r.temperatureRaw, 300);
    expect(r.counterRaw, 519);
    expect(r.chargeLeftRaw, 1000);
    expect(r.fullCapacityRaw, 980);
    expect(r.minutesToEmpty, 11 + 5 * 60 + 258 * 1440);
    expect(r.minutesToFull, 22 + 3 * 60 + 1440);
    expect(r.chargerInputRaw, 0x1270c);
  });

  test('a body that breaks an observed rule is refused', () {
    expect(parseGen4BatteryGaugeEvent(Uint8List(0)), isNull);
    expect(
        parseGen4BatteryGaugeEvent(Uint8List.sublistView(body, 0, 27)), isNull);
    expect(
        parseGen4BatteryGaugeEvent(Uint8List.fromList([...body, 0])), isNull);
    for (final broken in [
      {0: 2},
      {27: 1},
      {15: 60},
      {16: 24},
      {19: 60},
      {20: 24},
      {5: 0, 6: 0},
      {5: 0xff, 6: 0xff},
    ]) {
      expect(parseGen4BatteryGaugeEvent(change(broken)), isNull,
          reason: '$broken');
    }
  });

  test('parseEvent hands over the body and adds no decoded key', () {
    final inner = Uint8List.fromList(
        [0x30, 0, 63, 0, 1, 2, 3, 4, 0, 0, body.length, 0, ...body]);
    final e = parseEvent(inner)!;
    expect(e.body, orderedEquals(body));
    expect(e.eventId, EventId.extendedBatteryInformation);
    expect(e.decoded, isEmpty);
    expect(parseGen4BatteryGaugeEvent(e.body)!.millivolts, 4000);
  });
}
