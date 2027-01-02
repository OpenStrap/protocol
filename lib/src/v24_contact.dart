// v24_contact.dart — the capacitive touch sensor in a WHOOP 4 v24 record.
//
// PURE Dart. inner[64:72] was read as red, IR, "skin temperature" and ambient
// light. It holds no light and no temperature: it is two channels of the
// strap's capacitive touch sensor, each as a slow reference and a live count,
// and inner[13:15] is that sensor's status word.
//
// Evidence, one strap on firmware 41.17.6.0 (59,384 records in two recordings;
// the rules were found on the first and re-run unchanged on the second), plus
// the 629 distinct records of a second strap in decode_parity_cases.json:
//
//   - inner[14] bits 3, 6 and 7 are one-hot in every record of both straps;
//   - inner[14] bit 2 is `1000 * (count1 - reference1) >= 49 * reference1` in
//     59,381 of 59,384;
//   - reference 2 steps toward count 2 in 1,467 of 1,486 steps, as a running
//     average does;
//   - the strap's console names a capacitive sensor, and its on/off lines go
//     with these bits.
//
// Offsets are INNER (packet type 0x2f at inner[0]).

import 'dart:typed_data';

import 'constants.dart';

/// The touch sensor's own verdict, inner[14] bits 3 / 6 / 7.
enum V24TouchState { notTouching, touching, undecided }

/// The capacitive touch sensor of one v24 record. See [parseV24Contact].
///
/// NOT the strap's wear decision (events 9 / 10), which is made optically. The
/// two disagree at length: one strap reported itself worn through 8,203 records
/// that say [V24TouchState.notTouching] at 21-25 °C, nearly all with a heart
/// rate (the wearer confirmed it lay in a bag and on a table for part of them).
/// The touch sensor alone is no wear test either: 833 of 46,025 records in
/// firmware wear state 2 say not touching while the sensor in inner[72] reads
/// 28-34 °C. No rule built on this state has been checked against labelled
/// wear.
class V24Contact {
  final V24TouchState state;

  /// u16 @ inner[64] / inner[66], raw counts: the slow references.
  /// The same bytes as `R24.spo2RedRaw` / `R24.spo2IrRaw`.
  final int reference1;
  final int reference2;

  /// u16 @ inner[68] / inner[70], raw counts: the live values.
  /// The same bytes as `R24.skinTempRaw` / `R24.ambientRaw`.
  final int count1;
  final int count2;

  /// inner[13] and inner[14], raw. In inner[13], bits 6, 4 and 5 report a step
  /// into touching, not touching and undecided within the record (202 of 202,
  /// 36 of 36, 186 of 208 steps). Bit 7 is a lower contact threshold, near
  /// 1.7 % of the reference; it is not exact (14 of 59,384 records differ).
  /// The other bits are not decoded.
  final int statusLow;
  final int statusHigh;

  const V24Contact({
    required this.state,
    required this.reference1,
    required this.reference2,
    required this.count1,
    required this.count2,
    required this.statusLow,
    required this.statusHigh,
  });

  /// inner[14] bit 2, a separate firmware flag: count 1 is at least about 4.9 %
  /// above its reference (3 of 59,384 records differ, all at the threshold).
  ///
  /// NOT a stronger form of [V24TouchState.touching]: it was set in 8 records
  /// whose [state] was undecided. Read [state] for contact.
  bool get firmContactFlag => statusHigh & 0x04 != 0;
}

/// Decode the touch sensor of a WHOOP 4 **v24** record. Null for anything that
/// is not a 96-byte v24 record, and when the three state bits are not one-hot:
/// they were in every record seen, so another pattern is another layout.
V24Contact? parseV24Contact(Uint8List inner) {
  if (inner.length != 96 ||
      inner[0] != PacketType.historicalData ||
      inner[1] != 24) {
    return null;
  }
  final state = switch (inner[14] & 0xc8) {
    0x08 => V24TouchState.notTouching,
    0x40 => V24TouchState.touching,
    0x80 => V24TouchState.undecided,
    _ => null,
  };
  if (state == null) return null;
  final v = ByteData.sublistView(inner);
  return V24Contact(
    state: state,
    reference1: v.getUint16(64, Endian.little),
    reference2: v.getUint16(66, Endian.little),
    count1: v.getUint16(68, Endian.little),
    count2: v.getUint16(70, Endian.little),
    statusLow: inner[13],
    statusHigh: inner[14],
  );
}
