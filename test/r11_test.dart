import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

// R11 (0x2B/0x0B) container decode. No real R11 capture is checked into this
// repo, so this pins the parse math against synthetic bytes: slot 1's
// 25-byte descriptor at inner [13:38], then 100 int32-LE samples at inner
// [38:438], split into two 50-sample channels — see R11Raw's doc comment
// (protocol#25, protocol#89) for why, and for what is NOT claimed about the
// signal's meaning.
void main() {
  test('decodeR11Raw reads two 50-sample int32-LE channels', () {
    final b = List<int>.filled(438, 0);
    b[0] = 0x2b;
    b[1] = 0x0b;
    // ts u32 LE @ 7
    const ts = 31624534;
    b[7] = ts & 0xff;
    b[8] = (ts >> 8) & 0xff;
    b[9] = (ts >> 16) & 0xff;
    b[10] = (ts >> 24) & 0xff;

    // sub-seconds u16 LE @ 11
    b[11] = 0x34;
    b[12] = 0x72;

    void putI32(int off, int v) {
      b[off] = v & 0xff;
      b[off + 1] = (v >> 8) & 0xff;
      b[off + 2] = (v >> 16) & 0xff;
      b[off + 3] = (v >> 24) & 0xff;
    }

    // Slot-1 descriptor with non-zero bytes up to inner[37], so a read that
    // starts early picks them up instead of zeros.
    for (int i = 13; i < 38; i++) {
      b[i] = 0xa0 + (i & 0x0f);
    }
    // channel A: 150000 + i ; channel B: -2 + i (exercise the sign bit)
    for (int i = 0; i < 50; i++) {
      putI32(38 + 4 * i, 150000 + i);
      putI32(238 + 4 * i, -2 + i);
    }
    final hex = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

    final r = decodeR11Raw(hex);
    expect(r, isNotNull);
    expect(r!.ts, ts);
    expect(r.tsSubsec, 0x7234);
    expect(r.deviceTick, ts * 32768 + 0x7234);
    expect(r.channelA.length, 50);
    expect(r.channelB.length, 50);
    expect(r.channelA, [for (int i = 0; i < 50; i++) 150000 + i]);
    expect(r.channelB, [for (int i = 0; i < 50; i++) -2 + i]);

    // The last channel-B sample ends at inner[438]: one byte short is refused.
    final short = hex.substring(0, 437 * 2);
    expect(decodeR11Raw(short), isNull);
  });

  test('two frames of one second keep different ticks', () {
    R11Raw at(int sub) =>
        R11Raw(ts: 100, tsSubsec: sub, channelA: [], channelB: []);
    expect(at(31500).deviceTick - at(0).deviceTick, 31500);
    expect(R11Raw(ts: 100, channelA: [], channelB: []).tsSubsec, 0);
  });

  test('decodeR11Raw rejects non-R11 and short input', () {
    expect(decodeR11Raw('2f1805f1'), isNull); // wrong pkt/rec
    expect(decodeR11Raw('2b0b'), isNull); // too short
  });
}
