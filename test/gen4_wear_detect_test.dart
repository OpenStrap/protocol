// WHOOP 4 event 32 — the wear-detection state report. The vector is a real
// periodic off-body report (strap lying on a shelf, nobody wearing it) and
// the console line the firmware printed 2 ms before it.

import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

void main() {
  // Console: "SIGPROC-WEAR-DETECT V5: moving from state 3 to state 3
  // (debug = 0), state_cnt = 7200, opt_ir_near_m = 0.021745, opt_ir_m_ratio =
  // 7.079481, opt_amb_m = 0.000167, cap = 0 0 0 0 0, range_stab = 0.000000,
  // num_rec = 0, orient_60 = 0.000000, orient_30 = 0.000000, acc_x =
  // 0.053684, acc_y = -0.138406, sleep = 1, lm_w = 0, ..."
  final body = hexToBytes(
      '030300001c0000000000030001000000000000000000201c011c000000000000');

  test('the periodic off-body report decodes to the console line', () {
    final r = parseGen4WearDetectEvent(body)!;
    expect(r.fromState, 3);
    expect(r.toState, 3);
    expect(r.sameState, isTrue);
    expect(r.reasonCode, 0);
    expect(r.irNearX16, (0.021745 * 16).floor()); // 0
    expect(r.irRatioX4, (7.079481 * 4).floor()); // 28
    expect(r.ambientX16, (0.000167 * 16).floor()); // 0
    expect(r.capTouch, isFalse);
    expect(r.numRec, 0);
    expect(r.orient30, 0);
    expect(r.orient60, 0);
    expect(r.accXx64, (0.053684 * 64).floor()); // 3
    expect(r.accYx64, 0, reason: 'negative acc_y is stored as 0');
    expect(r.stateCnt, 7200);
    expect(r.rangeStab, 0.0);
  });

  test('any other body length is not this layout', () {
    expect(parseGen4WearDetectEvent(Uint8List(31)), isNull);
    expect(parseGen4WearDetectEvent(Uint8List(33)), isNull);
    expect(parseGen4WearDetectEvent(Uint8List(0)), isNull);
  });

  // SYNTHETIC, not from a strap: a non-zero value in every decoded field (and in
  // the undecoded bytes), to pin offsets and byte order.
  final synthetic = hexToBytes('060514472209010304'
      '0b2111aa0c7a1960a1a2a3a4a53412deadbeef0000203e');

  test('synthetic body: every field comes from its own offset', () {
    final r = parseGen4WearDetectEvent(synthetic)!;
    expect(r.fromState, 6);
    expect(r.toState, 5);
    expect(r.sameState, isFalse);
    expect(r.reasonCode, 20);
    expect(r.irNearX16, 71);
    expect(r.irRatioX4, 34);
    expect(r.ambientX16, 9);
    expect(r.capTouch, isTrue);
    expect(r.numRec, 3);
    expect(r.orient30, 4);
    expect(r.orient60, 11);
    expect(r.accXx64, 33);
    expect(r.accYx64, 17);
    expect(r.lmWCnt, 12);
    expect(r.lmHrPkMx2, 122);
    expect(r.lmHrPkDevX2, 25);
    expect(r.lmHarmPercX128, 96);
    expect(r.stateCnt, 0x1234);
    expect(r.rangeStab, 0.15625);
  });

  test('capTouch is byte 6; a non-finite range_stab is refused', () {
    final noCap = Uint8List.fromList(synthetic)..[6] = 0;
    expect(parseGen4WearDetectEvent(noCap)!.capTouch, isFalse);
    final nan = Uint8List.fromList(synthetic)
      ..[30] = 0xc0
      ..[31] = 0x7f;
    expect(parseGen4WearDetectEvent(nan), isNull);
  });
}
