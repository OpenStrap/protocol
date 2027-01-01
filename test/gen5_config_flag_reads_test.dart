// Replies to the config and flag read commands (115-118, 121, 128), as a
// WHOOP 5.0 on firmware 50.43.1.0 sent them on 1 January 2027. Every constant
// is a whole frame off the wire, header and both CRCs included.

import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

const flagCount = 'aa010c000100271124df7510010114009e114ae9';
const configCount = 'aa010c000100271124f273400101080049381d4f';
const flagName1 =
    'aa012c0001002cd124e0761101010101656e61626c655f7232325f7061636b6574730000000000000000000000000000d6a6581d';
const flagNameGap =
    'aa012c0001002cd12480765101010e0168725f63685f737769746368696e670000000000000000000000000000000000d87c9c8c';
const flagEnd =
    'aa012c0001002cd1248976510101ff00000000000000000000000000000000000000000000000000000000000000000046cae7da';
const configName0 =
    'aa012c0001002cd124f374410101000173696770726f635f776561725f646574656374000000000000000000000000009c53d864';
const configEnd =
    'aa012c0001002cd124fb74410101ff0000000000000000000000000000000000000000000000000000000000000000004e31a87f';
const flagValueOn =
    'aa014c00010032d124ed80230101656e61626c655f7232325f76345f7061636b657473000000000000000000000031000000000000000000000000000000000000000000000000000000000000000000bd7c77dd';
const flagValueOff =
    'aa014c00010032d124f18027010164697361626c655f7069705f7232365f7061636b65747300000000000000000032000000000000000000000000000000000000000000000000000000000000000000b2f58709';
const configValueText =
    'aa014c00010032d1248c796201016d61785f636f6c6c656374696f6e5f6261636b6c6f6700000000000000000000382e3300000000000000000000000000000000000000000000000000000000000000862511a9';
const configValueZero =
    'aa014c00010032d1248b79610101656e61626c655f7266696400000000000000000000000000000000000000000030000000000000000000000000000000000000000000000000000000000000000000c05eff82';

Map<String, dynamic> reply(String frameHex,
    {BandProfile profile = BandProfile.gen5}) {
  final f = parseFrame(hexToBytes(frameHex), profile: BandProfile.gen5)!;
  expect(f.decodable, isTrue);
  return parseCommandResponse(f.inner, profile: profile)!.decoded;
}

Uint8List innerOf(String frameHex) =>
    parseFrame(hexToBytes(frameHex), profile: BandProfile.gen5)!.inner;

void main() {
  test('the key counts', () {
    expect(reply(flagCount)['key_count'], 20);
    expect(reply(configCount)['key_count'], 8);
  });

  test('a key name comes with its id', () {
    final first = reply(flagName1);
    expect(first['key_id'], 1);
    expect(first['key_name'], 'enable_r22_packets');
    expect(first.containsKey('key_list_end'), isFalse);
    final config = reply(configName0);
    expect(config['key_id'], 0);
    expect(config['key_name'], 'sigproc_wear_detect');
  });

  test('the id is the key number, not the position in the walk', () {
    // The twelfth flag the band returned: ids 0x0C and 0x0D do not exist.
    final r = reply(flagNameGap);
    expect(r['key_id'], 0x0e);
    expect(r['key_name'], 'hr_ch_switching');
  });

  test('past the last key the reply marks the end and names nothing', () {
    for (final end in [flagEnd, configEnd]) {
      final r = reply(end);
      expect(r['cmd_status'], 1);
      expect(r['key_list_end'], isTrue);
      expect(r.containsKey('key_name'), isFalse);
      expect(r.containsKey('key_id'), isFalse);
    }
  });

  test('a flag value', () {
    final on = reply(flagValueOn);
    expect(on['key_name'], 'enable_r22_v4_packets');
    expect(on['key_value'], '1');
    final off = reply(flagValueOff);
    expect(off['key_name'], 'disable_pip_r26_packets');
    expect(off['key_value'], '2');
  });

  test('a config value is text, not one character', () {
    final r = reply(configValueText);
    expect(r['key_name'], 'max_collection_backlog');
    expect(r['key_value'], '8.3');
    expect(reply(configValueZero)['key_value'], '0');
  });

  test('every reply echoes the sequence number of its request', () {
    expect(reply(flagCount)['req_seq'], 0x10);
    expect(reply(configCount)['req_seq'], 0x40);
    expect(reply(flagValueOn)['req_seq'], 0x23);
  });

  test('a reply that is not SUCCESS decodes nothing', () {
    for (final frame in [flagCount, flagName1, flagValueOn, configValueText]) {
      for (final status in [0, 2, 3]) {
        final inner = Uint8List.fromList(innerOf(frame))..[4] = status;
        final d =
            parseCommandResponse(inner, profile: BandProfile.gen5)!.decoded;
        expect(d.keys, unorderedEquals(['req_seq', 'cmd_status']),
            reason: 'status $status');
      }
    }
  });

  test('another revision, or a short body, decodes nothing', () {
    for (final frame in [flagCount, flagName1, flagValueOn]) {
      final rev = Uint8List.fromList(innerOf(frame))..[5] = 2;
      expect(parseCommandResponse(rev, profile: BandProfile.gen5)!.decoded.keys,
          unorderedEquals(['req_seq', 'cmd_status']));
      final short = Uint8List.sublistView(innerOf(frame), 0, 7);
      expect(
          parseCommandResponse(short, profile: BandProfile.gen5)!.decoded.keys,
          unorderedEquals(['req_seq', 'cmd_status']));
    }
  });

  test('a name that is not clean ASCII is not reported', () {
    final inner = Uint8List.fromList(innerOf(flagName1))..[10] = 0x90;
    final d = parseCommandResponse(inner, profile: BandProfile.gen5)!.decoded;
    expect(d.containsKey('key_name'), isFalse);
    expect(d.containsKey('key_id'), isFalse);
  });

  test('a value that is not clean ASCII is not reported as empty', () {
    // The value field starts at inner[38]. '1' is there on the wire.
    for (final at in [38, 39]) {
      final inner = Uint8List.fromList(innerOf(flagValueOn))..[at] = 0x90;
      final d = parseCommandResponse(inner, profile: BandProfile.gen5)!.decoded;
      expect(d['key_name'], 'enable_r22_v4_packets');
      expect(d.containsKey('key_value'), isFalse, reason: 'byte $at');
    }
    final empty = Uint8List.fromList(innerOf(flagValueOn))..[38] = 0;
    expect(
        parseCommandResponse(empty, profile: BandProfile.gen5)!
            .decoded['key_value'],
        '');
  });

  test('WHOOP 4 is left alone: these layouts were only seen on gen5', () {
    for (final frame in [flagCount, flagName1, flagValueOn]) {
      expect(reply(frame, profile: BandProfile.gen4).keys,
          unorderedEquals(['req_seq', 'cmd_status']));
    }
  });
}
