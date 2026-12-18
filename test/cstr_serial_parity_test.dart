// Differential check: old hand-rolled cstr/_validSerial kept here as oracles.
import 'dart:math';
import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

String oldCstr(Uint8List body, int start, int end) {
  final sb = StringBuffer();
  for (int i = start; i < end && i < body.length; i++) {
    final c = body[i];
    if (c == 0) break;
    if (c < 0x20 || c >= 0x7F) return '';
    sb.writeCharCode(c);
  }
  return sb.toString();
}

bool oldValid(String s) {
  if (s.length < 6 || s.length > 13) return false;
  for (final c in s.codeUnits) {
    final isDigit = c >= 0x30 && c <= 0x39;
    final isUpper = c >= 0x41 && c <= 0x5A;
    final isLower = c >= 0x61 && c <= 0x7A;
    if (!(isDigit || isUpper || isLower)) return false;
  }
  return true;
}

void main() {
  test('gen5 hello serial matches old cstr on random bodies', () {
    final r = Random(7);
    final pool = [0, 0x1f, 0x20, 0x41, 0x7e, 0x7f, 0xff, 0x30, 0x7a];
    for (var n = 0; n < 500; n++) {
      final body = Uint8List(Gen5HelloInfo.semanticBodyLen + r.nextInt(8));
      for (var i = 14; i < 30; i++) {
        body[i] = r.nextBool() ? pool[r.nextInt(pool.length)] : r.nextInt(256);
      }
      expect(Gen5HelloInfo.parse(body)!.serial, oldCstr(body, 14, 25));
    }
  });

  test('hello serial validity matches old _validSerial', () {
    final r = Random(9);
    const chars = 'AZaz09 -_\x7e\x20';
    for (var n = 0; n < 600; n++) {
      final len = r.nextInt(16);
      final s = String.fromCharCodes(
          List.generate(len, (_) => chars.codeUnitAt(r.nextInt(chars.length))));
      final body = Uint8List(40);
      for (var i = 0; i < len && 16 + i < 40; i++) {
        body[16 + i] = s.codeUnitAt(i);
      }
      final got = parseHello(body).serial;
      final tok = oldCstr(body, 16, 40);
      expect(got, oldValid(tok) ? tok : isNull, reason: tok);
    }
  });
}
