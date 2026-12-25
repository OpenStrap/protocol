import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

const _s = 1000000000;

/// 2026-12-04 21:00:00 UTC, on the band's epoch and on Unix's.
const _t = 1796418000 - kPolarEpochOffsetSec;
const _unix = 1796418000;

List<int> _le(int v, int n) => [for (var i = 0; i < n; i++) (v >> (8 * i)) & 0xFF];
List<int> _f32(double v) =>
    (ByteData(4)..setFloat32(0, v, Endian.little)).buffer.asUint8List();

List<int> _frame(int type, int tNs, int frameType, List<int> data) =>
    [type, ..._le(tNs, 8), frameType, ...data];

List<int> _file(List<List<int>> frames,
        {List<int> settings = const [], String at = '2026-12-04 21:00:00'}) =>
    [
      0, ..._le(0x3D7C4C2B, 4), ...List.filled(12, 0), ...at.codeUnits, 0,
      settings.length, ...settings, 1, 0,
      for (final f in frames) ...[..._le(f.length, 2), ...f],
    ];

void main() {
  test('control bytes', () {
    expect(polarPmdOfflineStart(2, {0: 10, 1: 16, 2: 8, 4: 3, 5: 1}),
        [2, 0x82, 0, 1, 10, 0, 1, 1, 16, 0, 2, 1, 8, 0, 4, 1, 3]);
    expect(polarPmdOfflineStart(14), [2, 0x8E]);
    expect(polarPmdOfflineStop(3), [3, 3]);
    expect(polarPmdOfflineSettingsRequest(7), [1, 0x87]);
    expect(polarPmdStatusRequest(), [5]);
    expect(() => polarPmdOfflineStart(2, {9: 1}), throwsArgumentError);
    expect(pftpRemoveRequest('/U/0/').sublist(2),
        pftpOperation(kPftpCmdRemove, '/U/0/'));
  });

  test('features, status and settings', () {
    expect(polarPmdFeatures([0x0F, 0x8C, 0x40]), {2, 3, 7, 14});
    expect(polarPmdFeatures([0x0F, 0x08]), {3});
    expect(polarPmdFeatures([0x00, 0x08]), isNull);
    expect(polarPmdOfflineActive([0x02, 0x43, 0x87, 0xCE]), {7, 14});
    expect(parsePolarPmdSettings([0, 2, 26, 0, 52, 0, 4, 1, 3]),
        {0: [26, 52], 4: [3]});
    expect(parsePolarPmdSettings(const []), isEmpty);
    expect(parsePolarPmdSettings([0, 2, 26, 0]), isNull);
    expect(parsePolarPmdSettings([99, 1, 0]), isNull);
  });

  test('file names', () {
    expect(polarRecType('PPI0.REC'), 3);
    expect(polarRecType('SKINTEMP12.REC'), 7);
    expect(polarRecType('ACC.REC'), 2);
    expect(polarRecType('HR.REC'), 14);
    expect(polarRecType('GYRO.REC'), isNull);
    expect(polarRecType('ACC.BPB'), isNull);
  });

  test('raw acceleration is spaced from the frame before it', () {
    List<int> xyz(int x, int y, int z) =>
        [..._le(x, 2), ..._le(y, 2), ..._le(z, 2)];
    final r = parsePolarRecording(
        _file([
          _frame(2, (_t + 1) * _s, 1, [...xyz(0, 0, 1000), ...xyz(0, -500, 0)]),
          _frame(2, (_t + 3) * _s, 1, [...xyz(1, 2, 3), ...xyz(4, 5, 6)]),
          // Not whole samples: skipped, and its second not spread over.
          _frame(2, (_t + 4) * _s, 1, [1]),
          _frame(2, (_t + 5) * _s, 1, [...xyz(1, 2, 3), ...xyz(4, 5, 6)]),
          // An hour later: the hole is not spread over.
          _frame(2, (_t + 3600) * _s, 1, [...xyz(1, 2, 3), ...xyz(4, 5, 6)]),
        ], settings: [0, 1, 2, 0]),
        2)!;
    expect(r.startSec, _unix);
    expect(r.incomplete, isTrue, reason: 'one frame was skipped');
    expect([for (final s in r.acc) (s.tsNs - _unix * _s) / _s],
        [0.5, 1, 2, 3, 4.5, 5, 3599.5, 3600]);
    expect((r.acc[0].zG, r.acc[1].yG), (1.0, -0.5));
  });

  test('compressed acceleration', () {
    expect(polarDeltaDecode([1, 0, 2, 0, 3, 0, 4, 1, 0xF1, 0x02], 3, 16), [
      [1, 2, 3],
      [2, 1, 5],
    ]);
    expect(polarDeltaDecode([0xFF, 0xFF, 0, 2], 1, 16), [[-1], [-1], [-1]]);
    expect(polarDeltaDecode([1, 0, 2, 0, 3, 0, 4, 1, 0xF1], 3, 16), isNull);
    expect(polarDeltaDecode([1, 0], 3, 16), isNull);
    final r = parsePolarRecording(
        _file([
          _frame(2, _t * _s, 0x81, [1, 0, 2, 0, 3, 0, 4, 1, 0xF1, 0x02]),
        ], settings: [0, 1, 26, 0, 5, 1, ..._f32(2)]),
        2)!;
    expect((r.acc.last.xG, r.acc.last.yG, r.acc.last.zG),
        (0.004, 0.002, 0.01));
  });

  test('beats are timed back from the last one', () {
    List<int> beat(int ms) => [60, ..._le(ms, 2), 5, 0, 6];
    final r = parsePolarRecording(
        _file([
          _frame(3, _t * _s, 0, [...beat(1000), ...beat(800)]),
          _frame(3, 0, 0, beat(900)),
        ]),
        3)!;
    expect([for (final p in r.ppi) p.ppiMs], [1000, 800, 900]);
    expect(r.incomplete, isFalse);
    expect(r.ppiEndNs, [_unix * _s - 800000000, _unix * _s, null]);
  });

  test('heart rate and skin temperature', () {
    final hr = parsePolarRecording(
        _file([
          _frame(14, _t * _s, 0, [60, 0, 62]),
          _frame(14, (_t + 1) * _s, 1, [63, 1, 64]),
          _frame(14, (_t + 2) * _s, 1, [63, 1, 64, 65]),
          _frame(14, (_t + 9) * _s, 0, [70]),
        ]),
        14)!;
    expect((hr.hr.join(','), hr.hrEndNs), ('60,0,62,63', (_unix + 1) * _s));
    final foreign = parsePolarRecording(
        _file([
          _frame(14, _t * _s, 0, [60]),
          _frame(9, (_t + 1) * _s, 0, [61]),
          _frame(14, (_t + 2) * _s, 0, [62]),
        ]),
        14)!;
    expect((foreign.hr.join(','), foreign.hrEndNs, foreign.incomplete),
        ('60', _unix * _s, true));
    final c = parsePolarRecording(
        _file([
          _frame(7, _t * _s, 0, [..._f32(33.5), ..._f32(-300)]),
        ], settings: [0, 1, 1, 0]),
        7)!;
    expect(c.skinTempC, [((_unix - 1) * _s, 33.5)]);
    final bits = ByteData.sublistView(Uint8List.fromList(_f32(33.5)));
    final packed = parsePolarRecording(
        _file([
          _frame(7, _t * _s, 0x80, [..._le(bits.getUint32(0, Endian.little), 4), 0, 1]),
        ], settings: [0, 1, 1, 0]),
        7)!;
    expect([for (final (_, v) in packed.skinTempC) v], [33.5, 33.5]);
  });

  test('a file cut short keeps the frames before the cut', () {
    final whole = _file([
      _frame(14, _t * _s, 0, [60, 61]),
      _frame(14, (_t + 2) * _s, 0, [62, 63]),
    ]);
    final r = parsePolarRecording(whole.sublist(0, whole.length - 1), 14)!;
    expect((r.hr.join(','), r.incomplete), ('60,61', true));
  });

  test('a header that does not read is null', () {
    final f = _frame(14, _t * _s, 0, [60]);
    expect(parsePolarRecording(_file([f])..[1] = 0, 14), isNull);
    expect(parsePolarRecording(_file([f])..[0] = 1, 14), isNull);
    expect(parsePolarRecording(_file([f], at: '2026-13-04 21:00:00'), 14), isNull);
    // Every shorter prefix is refused or cut short, never a throw.
    final whole = _file([f], settings: [0, 1, 2, 0]);
    for (var n = 0; n < whole.length; n++) {
      expect(parsePolarRecording(whole.sublist(0, n), 14)?.hr ?? const [],
          isEmpty, reason: 'first $n bytes');
    }
  });

  test('per-second means', () {
    PolarAccSample s(int ns, double x) =>
        PolarAccSample(tsNs: ns, xG: x, yG: 0, zG: 1);
    expect(polarAccPerSecond([s(5 * _s, 1), s(5 * _s + 9, 3), s(6 * _s, 4)]),
        {5: (2.0, 0.0, 1.0), 6: (4.0, 0.0, 1.0)});
  });
}
