// gen4_battery_gauge.dart — WHOOP 4 event 63: the strap's battery-gauge report.
//
// PURE Dart. Firmware 41.17.6.0 sends event 63 next to event 3 with a fixed
// 28-byte body. Checked on one strap against 450 events in two recordings; the
// layout was worked out on the first (352 events) and held unchanged on the
// second (98 events, 450 of 450 in all):
//
//   - the millivolts equal event 3's of the same second;
//   - body[15:19] and body[19:23] equal event 3's body[11:15] and body[15:19];
//   - body[0] is 1, body[27] is 0, and the minutes and hours stay in range.
//
// Offsets are BODY offsets (EventInfo.body, i.e. inner[12:]).

import 'dart:typed_data';

import 'control.dart';

/// Decoded WHOOP 4 event-63 body. See [parseGen4BatteryGaugeEvent].
///
/// Confirmed: the voltage and both times, which event 3 repeats. Every other
/// field is a raw integer: the docs name the reading that fits, and none of
/// those units or meanings is confirmed.
///
/// Event 3 already reports charge and voltage: do not store this as a second
/// reading.
class Gen4BatteryGaugeReport {
  /// i16 @ [1] and [3]. Look like the current now and averaged, in about
  /// 0.01 mA.
  final int currentRaw;
  final int averageCurrentRaw;

  /// u16 @ [5]. Equals event 3's millivolts.
  final int millivolts;

  /// u16 @ [7]. Looks like the gauge's temperature in tenths of a degree
  /// Celsius. Not skin temperature.
  final int temperatureRaw;

  /// u16 @ [9]. A counter that rises as charge moves in or out of the cell.
  final int counterRaw;

  /// u16 @ [11]. Looks like the charge left, in 0.1 mAh. Not strictly
  /// proportional to event 3's state of charge.
  final int chargeLeftRaw;

  /// u16 @ [13]. Looks like the gauge's full-capacity estimate, per mille. NOT
  /// battery health: it moved from 937 to 976 within one day on one strap.
  final int fullCapacityRaw;

  /// u8 minutes @ [15], u8 hours @ [16], u16 days @ [17], as minutes.
  ///
  /// NOT a forecast from use. It stays in one ratio to [chargeLeftRaw] whatever
  /// the strap does; if that field is 0.1 mAh, the ratio is a load of 1.91-2.00
  /// mA. That ties the two fields together, it does not prove the unit.
  final int minutesToEmpty;

  /// The same three fields @ [19], [20] and [21], to full.
  final int minutesToFull;

  /// u32 @ [23]. 26 with the charger away, thousands while one supplies power.
  final int chargerInputRaw;

  const Gen4BatteryGaugeReport({
    required this.currentRaw,
    required this.averageCurrentRaw,
    required this.millivolts,
    required this.temperatureRaw,
    required this.counterRaw,
    required this.chargeLeftRaw,
    required this.fullCapacityRaw,
    required this.minutesToEmpty,
    required this.minutesToFull,
    required this.chargerInputRaw,
  });
}

/// Decode the 28-byte body of a WHOOP 4 event 63. Null for any other length or
/// for a body that breaks a rule every observed one keeps: first byte 1, last
/// byte 0, minutes below 60, hours below 24, a voltage a Li-ion cell can have.
///
/// WHOOP 4 only: this layout was never checked on a gen5 strap.
Gen4BatteryGaugeReport? parseGen4BatteryGaugeEvent(Uint8List body) {
  if (body.length != 28 || body[0] != 1 || body[27] != 0) return null;
  if (body[15] >= 60 || body[16] >= 24) return null;
  if (body[19] >= 60 || body[20] >= 24) return null;
  final mv = u16(body, 5);
  if (mv < 2500 || mv > 4500) return null;
  final v = ByteData.sublistView(body);
  int minutes(int o) => body[o] + 60 * body[o + 1] + 1440 * u16(body, o + 2);
  return Gen4BatteryGaugeReport(
    currentRaw: v.getInt16(1, Endian.little),
    averageCurrentRaw: v.getInt16(3, Endian.little),
    millivolts: mv,
    temperatureRaw: u16(body, 7),
    counterRaw: u16(body, 9),
    chargeLeftRaw: u16(body, 11),
    fullCapacityRaw: u16(body, 13),
    minutesToEmpty: minutes(15),
    minutesToFull: minutes(19),
    chargerInputRaw: u32(body, 23),
  );
}
