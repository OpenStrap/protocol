import 'dart:math';
import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

int _slow(List<int> data) {
  int crc = 0xFFFFFFFF;
  for (final b in data) {
    crc ^= b;
    for (int k = 0; k < 8; k++) {
      crc = (crc & 1) != 0 ? (0xEDB88320 ^ (crc >>> 1)) : (crc >>> 1);
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

void main() {
  test('sliced crc32 matches bitwise reference, incl. unaligned views', () {
    final r = Random(7);
    final big = Uint8List.fromList(List.generate(4200, (_) => r.nextInt(256)));
    for (final len in [0, 1, 3, 4, 5, 97, 2000, 4100]) {
      for (final off in [0, 1, 3]) {
        final v = Uint8List.sublistView(big, off, off + len);
        expect(crc32(v), _slow(v), reason: 'len $len off $off');
        expect(crc32(v.toList()), _slow(v));
      }
    }
  });

  test('reassembler: chunked feed with null padding yields every frame', () {
    final r = Random(3);
    final frames = <Uint8List>[
      for (int i = 0; i < 40; i++)
        buildFrame(Uint8List.fromList(
            List.generate(8 + r.nextInt(900), (_) => r.nextInt(256)))),
    ];
    final stream = BytesBuilder();
    for (final f in frames) {
      stream.add(f);
      stream.add(Uint8List(r.nextInt(3)));
    }
    final bytes = stream.toBytes();
    final ra = FrameReassembler();
    final got = <Frame>[];
    for (int i = 0; i < bytes.length; i += 244) {
      got.addAll(ra.feed(bytes.sublist(i, min(i + 244, bytes.length))));
    }
    expect(got.length, frames.length);
    expect(got.every((f) => f.valid), isTrue);
    expect(ra.resyncs, 0);
  });
}
