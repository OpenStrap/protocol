// Hand-built bytes for the live stream parsers. Nothing here touches a
// device or the clock: every expected number comes from the bytes below.

import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

const int _sec = 1577836800; // 2020-01-01T00:00:00Z

Uint8List hrRecords(List<(int, int)> samples) {
  final out = BytesBuilder();
  for (final (sec, bpm) in samples) {
    final bd = ByteData(5)
      ..setUint32(0, sec, Endian.little)
      ..setUint8(4, bpm);
    out.add(bd.buffer.asUint8List());
  }
  return out.toBytes();
}

Uint8List hrBlocks(List<(int, List<int>)> blocks) {
  final out = BytesBuilder();
  for (final (start, bpms) in blocks) {
    final head = ByteData(6)
      ..setUint32(0, start, Endian.little)
      ..setUint16(4, bpms.length, Endian.little);
    out.add(head.buffer.asUint8List());
    out.add(bpms);
  }
  return out.toBytes();
}

/// Packs nine 12-bit values the way the realtime accel frame does.
Uint8List garminAccel(List<int> raw) {
  final b = Uint8List(16);
  for (var i = 0; i < 9; i++) {
    final base = 2 + (i ~/ 2) * 3;
    final v = raw[i] & 0xfff;
    if (i.isEven) {
      b[base] = v & 0xff;
      b[base + 1] = (v >> 8) & 0x0f;
    } else {
      b[base + 1] |= (v & 0x0f) << 4;
      b[base + 2] = v >> 4;
    }
  }
  return b;
}

void main() {
  group('huami second hr records', () {
    test('parses records and drops a trailing partial one', () {
      final b = hrRecords([(_sec, 70), (_sec + 1, 0), (_sec + 2, 88)]);
      final partial = Uint8List.fromList([...b, 0x01, 0x02]);
      expect(parseHuami2021SecondHr(partial), [(_sec, 70), (_sec + 2, 88)]);
    });

    test('empty input gives an empty list', () {
      expect(parseHuami2021SecondHr(Uint8List(0)), isEmpty);
    });

    test('rejects an epoch before the floor', () {
      final b = hrRecords([(1000000000, 70)]);
      expect(parseHuami2021SecondHr(b), isEmpty);
    });
  });

  group('huami second hr blocks', () {
    test('places each sample at start plus k and filters no readings', () {
      final b = hrBlocks([(_sec, [70, 0, 88])]);
      expect(parseHuami2021SecondHrBlocks(b), [(_sec, 70), (_sec + 2, 88)]);
    });

    test('keeps the later value when a second repeats', () {
      final b = hrBlocks([
        (_sec, [60, 61]),
        (_sec, [90, 91]),
      ]);
      expect(parseHuami2021SecondHrBlocks(b), [(_sec, 90), (_sec + 1, 91)]);
    });

    test('a block with an unset start is dropped, the next one kept', () {
      expect(
          parseHuami2021SecondHrBlocks(hrBlocks([
            (_sec - 1, [70, 71]),
            (_sec + 5, [72]),
          ])),
          [(_sec + 5, 72)]);
    });

    test('a block past the end stops the walk', () {
      final good = hrBlocks([(_sec, [70, 71])]);
      final truncated = Uint8List.fromList([...good, 0x00, 0x01, 0x02]);
      expect(parseHuami2021SecondHrBlocks(truncated), [(_sec, 70), (_sec + 1, 71)]);
    });

    test('empty input gives an empty list', () {
      expect(parseHuami2021SecondHrBlocks(Uint8List(0)), isEmpty);
    });
  });

  group('huami live acceleration', () {
    test('counts are divided by counts per g', () {
      final d = ByteData(12)
        ..setInt16(0, 4100, Endian.little)
        ..setInt16(2, -4100, Endian.little)
        ..setInt16(10, 8200, Endian.little);
      expect(parseHuami2021RawAccel([0x00, 0x07, ...d.buffer.asUint8List()]),
          [(1.0, -1.0, 0.0), (0.0, 0.0, 2.0)]);
    });

    test('another packet type, an empty body or a part sample is null', () {
      expect(parseHuami2021RawAccel([0x01, 0, 1, 2, 3, 4, 5, 6]), isNull);
      expect(parseHuami2021RawAccel([0x00, 0x00]), isNull);
      expect(parseHuami2021RawAccel([0x00, 0, 1, 2, 3, 4, 5, 6, 7]), isNull);
    });
  });

  group('garmin realtime heart rate', () {
    test('reads bpm from byte 1', () {
      expect(parseGarminRealtimeHr([0x00, 72]), 72);
    });

    test('too short or out of range is null', () {
      expect(parseGarminRealtimeHr([72]), isNull);
      expect(parseGarminRealtimeHr([0x00, 10]), isNull);
      expect(parseGarminRealtimeHr([0x00, 255]), isNull);
    });
  });

  group('garmin realtime respiration', () {
    test('reads a little-endian millisecond interval', () {
      expect(parseGarminRealtimeRr([0x10, 0x02]), 528);
    });

    test('too short or out of range is null', () {
      expect(parseGarminRealtimeRr([0x10]), isNull);
      expect(parseGarminRealtimeRr([0x00, 0x01]), isNull);
      expect(parseGarminRealtimeRr([0x00, 0x10]), isNull);
    });
  });

  group('garmin realtime accel', () {
    test('sign extends a 12-bit value and divides by 256', () {
      final g = parseGarminRealtimeAccel(garminAccel(List.filled(9, 0xf00)));
      expect(g, isNotNull);
      expect(g!.first, (-1.0, -1.0, -1.0));
      expect(g.length, 3);
    });

    test('reads three triples in x y z order', () {
      final g = parseGarminRealtimeAccel(garminAccel([0, 256, -256, 512, 0, 0, 0, 0, 0]));
      expect(g, [
        (0.0, 1.0, -1.0),
        (2.0, 0.0, 0.0),
        (0.0, 0.0, 0.0),
      ]);
    });

    test('any length other than 16 is null', () {
      expect(parseGarminRealtimeAccel(Uint8List(15)), isNull);
      expect(parseGarminRealtimeAccel(Uint8List(17)), isNull);
    });
  });
}
