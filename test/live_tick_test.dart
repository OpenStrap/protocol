// Live R10 / R11 timestamps across a second boundary, and matching the two
// streams by tick. The R10 bytes are the real frame in test/r10_fixture.hex
// with its timestamp changed; the R11 frames are synthetic.

import 'dart:io';
import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

/// The usual distance between two frames, in 1/32768 s.
const step = 31504;

void main() {
  final fixture =
      hexToBytes(File('test/r10_fixture.hex').readAsStringSync().trim());

  String stamped(Uint8List frame, int tick) {
    final b = Uint8List.fromList(frame);
    ByteData.sublistView(b)
      ..setUint32(7, tick ~/ 32768, Endian.little)
      ..setUint16(11, tick % 32768, Endian.little);
    return b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  }

  R10Imu r10(int tick) => decodeR10Imu(stamped(fixture, tick))!;
  R11Raw r11(int tick) => decodeR11Raw(stamped(
      Uint8List(438)
        ..[0] = 0x2b
        ..[1] = 0x0b,
      tick))!;

  test('the tick runs on when the sub-seconds roll over', () {
    const last = 1000 * 32768 + 32767;
    for (final (ts, sub, tick) in [
      (r10(last).ts, r10(last).tsSubsec, r10(last).deviceTick),
      (r11(last).ts, r11(last).tsSubsec, r11(last).deviceTick),
    ]) {
      expect((ts, sub, tick), (1000, 32767, last));
    }
    for (final (ts, sub, tick) in [
      (r10(last + 1).ts, r10(last + 1).tsSubsec, r10(last + 1).deviceTick),
      (r11(last + 1).ts, r11(last + 1).tsSubsec, r11(last + 1).deviceTick),
    ]) {
      expect((ts, sub, tick), (1001, 0, last + 1));
    }
  });

  test('the largest timestamp does not wrap', () {
    const max = 0xffffffff * 32768 + 32767;
    expect(r10(max).deviceTick, max);
    expect(r11(max).deviceTick, max);
  });

  test('evenly spaced frames: two share a second, no tick repeats', () {
    // 30 frames cover less than 30 seconds.
    final frames = [for (var i = 0; i < 30; i++) r10(1000 * 32768 + i * step)];
    expect({for (final f in frames) f.ts}.length, lessThan(30));
    expect({for (final f in frames) f.deviceTick}, hasLength(30));
    for (var i = 1; i < 30; i++) {
      expect(frames[i].deviceTick - frames[i - 1].deviceTick, step);
    }
  });

  test('R10 and R11 match by tick, also with two frames in one second', () {
    // Ticks 0 and 1 are in one second; R11 misses frame 2 and has one more.
    final ticks = [for (var i = 0; i < 6; i++) 1000 * 32768 + 100 + i * step];
    final motion = [for (final t in ticks) r10(t)];
    final optical = {
      for (final t in [ticks[5] + step, ...ticks.reversed])
        if (t != ticks[2]) t: r11(t),
    };
    final byTick = {for (final f in optical.values) f.deviceTick: f};
    expect(motion[0].ts, motion[1].ts);
    final matched = [
      for (final m in motion)
        if (byTick.containsKey(m.deviceTick)) m.deviceTick,
    ];
    expect(matched, [ticks[0], ticks[1], ticks[3], ticks[4], ticks[5]]);
    // One tick off is another moment.
    expect(byTick.containsKey(r10(ticks[0] + 1).deviceTick), isFalse);
  });
}
