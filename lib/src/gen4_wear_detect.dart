// gen4_wear_detect.dart — WHOOP 4 event 32: the wear-detection state report.
//
// PURE Dart. The WHOOP 4 firmware (harvard 41.17.6.0) prints, on its console
// log, one line per wear-detection state change:
//
//   SIGPROC-WEAR-DETECT V5: moving from state 3 to state 1 (debug = 20),
//   state_cnt = 2714, opt_ir_near_m = 4.488231, opt_ir_m_ratio = 8.536754,
//   opt_amb_m = 0.000192, cap = 1 1 1 1 1, range_stab = 0.000000,
//   num_rec = 0, orient_60 = 2.000000, orient_30 = 2.000000,
//   acc_x = 0.525303, acc_y = -0.111650, sleep = 0, lm_w = 0, ...
//
// and emits an event 32 right after it. Paired by time only, in 185 of 185
// line/event pairs the event body carries the line's values at the offsets
// decoded below (the scaled bytes are floored), so
// the field names here are the firmware's own. What each quantity MEANS
// physically (which photodiode "ir_near" is, what "lm" abbreviates) is not
// established and is not claimed.
//
// The firmware's own name for the event id (from its console log) is
// EVENTPKT_CAPTOUCH_AUTOTHRESHOLD; on this firmware it carries the report
// above. Offsets are BODY offsets (EventInfo.body, i.e. inner[12:]).

import 'dart:typed_data';

/// Decoded WHOOP 4 event-32 body. See [parseGen4WearDetectEvent].
class Gen4WearDetectReport {
  /// Wear-detector state before / after. Seen: 1, 2, 3, 5, 6. State 3 is the
  /// off-body state (entered at all 37 observed wear-offs, left at all 37
  /// wear-ons): the strap repeats a `3 → 3` report (reason 0) every
  /// 7,200 record periods (about 1 h 55 min) while it lies off the body. The
  /// other states are not named.
  final int fromState;
  final int toState;

  /// The console line's `debug = N`: which rule fired. 25 distinct values
  /// between 0 and 48 seen (0 on the periodic report). Not decoded.
  final int reasonCode;

  /// floor(opt_ir_near_m × 16), saturating at 255.
  final int irNearX16;

  /// floor(opt_ir_m_ratio × 4), saturating at 255.
  final int irRatioX4;

  /// floor(opt_amb_m × 16), saturating at 255.
  final int ambientX16;

  /// The newest of the five capacitive-sensor samples the line prints.
  final bool capTouch;

  /// `num_rec`.
  final int numRec;

  /// `orient_30` and `orient_60` (small integers, 0-11 seen).
  final int orient30;
  final int orient60;

  /// floor(acc_x × 64) and floor(acc_y × 64), acc_x/acc_y as the console
  /// prints them; a negative component is stored as 0, so 0 means "zero or
  /// negative", not "level".
  final int accXx64;
  final int accYx64;

  /// `lm_w_cnt`, floor(lm_hr_pk_m × 2), floor(lm_hr_pk_dev × 2),
  /// floor(lm_harm_perc × 128).
  final int lmWCnt;
  final int lmHrPkMx2;
  final int lmHrPkDevX2;
  final int lmHarmPercX128;

  /// `state_cnt`, u16 @ body[22].
  final int stateCnt;

  /// `range_stab`, float32 @ body[28].
  final double rangeStab;

  const Gen4WearDetectReport({
    required this.fromState,
    required this.toState,
    required this.reasonCode,
    required this.irNearX16,
    required this.irRatioX4,
    required this.ambientX16,
    required this.capTouch,
    required this.numRec,
    required this.orient30,
    required this.orient60,
    required this.accXx64,
    required this.accYx64,
    required this.lmWCnt,
    required this.lmHrPkMx2,
    required this.lmHrPkDevX2,
    required this.lmHarmPercX128,
    required this.stateCnt,
    required this.rangeStab,
  });

  /// The from and to state are equal. Of 86 such reports, 82 were the 3 → 3
  /// off-body report, three were 2 → 2 and one was 6 → 6.
  bool get sameState => fromState == toState;
}

/// Decode the 32-byte body of a WHOOP 4 event 32. Null for any other length:
/// all 187 event-32 bodies seen on this firmware had exactly 32 bytes, and a
/// different length is a different layout.
///
/// Not decoded and left in the raw body: bytes 12, 17-21 and 24-27, and the
/// console line's `sleep` and `lm_w`.
Gen4WearDetectReport? parseGen4WearDetectEvent(Uint8List body) {
  if (body.length != 32) return null;
  final v = body.buffer.asByteData(body.offsetInBytes, body.lengthInBytes);
  final rangeStab = v.getFloat32(28, Endian.little);
  if (!rangeStab.isFinite) return null;
  return Gen4WearDetectReport(
    fromState: body[0],
    toState: body[1],
    reasonCode: body[2],
    irNearX16: body[3],
    irRatioX4: body[4],
    ambientX16: body[5],
    capTouch: body[6] != 0,
    numRec: body[7],
    orient30: body[8],
    orient60: body[9],
    accXx64: body[10],
    accYx64: body[11],
    lmWCnt: body[13],
    lmHrPkMx2: body[14],
    lmHrPkDevX2: body[15],
    lmHarmPercX128: body[16],
    stateCnt: v.getUint16(22, Endian.little),
    rangeStab: rangeStab,
  );
}
