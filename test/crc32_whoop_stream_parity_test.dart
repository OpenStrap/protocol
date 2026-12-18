import 'dart:math';
import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

// old implementation, kept as the oracle
final Uint32List _t = () {
  final table = Uint32List(256);
  for (int n = 0; n < 256; n++) {
    int c = n;
    for (int k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    table[n] = c;
  }
  return table;
}();

int _old(List<int> data) {
  int crc = 0xFFFFFFFF;
  for (final b in data) {
    crc = _t[(crc ^ b) & 0xFF] ^ (crc >>> 8);
  }
  return (crc ^ 0xF43F44AC) & 0xFFFFFFFF;
}

void main() {
  test('crc32WhoopStream matches the old table loop', () {
    expect(crc32WhoopStream(const []), _old(const []));
    expect(crc32WhoopStream(const [0]), _old(const [0]));
    expect(crc32WhoopStream(const [300, -5, 255]), _old(const [300, -5, 255]));
    final r = Random(7);
    for (int i = 0; i < 500; i++) {
      final bytes = List<int>.generate(r.nextInt(200), (_) => r.nextInt(256));
      expect(crc32WhoopStream(bytes), _old(bytes));
      expect(crc32WhoopStream(Uint8List.fromList(bytes)), _old(bytes));
    }
    final buf = Uint8List.fromList(List<int>.generate(96, (_) => r.nextInt(256)));
    final view = Uint8List.sublistView(buf, 1, 93);
    expect(crc32WhoopStream(view), _old(view));
  });
}
