// The Polar PFTP framing and directory decoders.
//
// NOTHING HERE HAS MET HARDWARE. Fixtures are built from the wire layout, not
// captured off a device. They pin the decode and the framing; they do not
// prove a real device behaves this way.

import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

PftpFeed _feedAll(PftpReassembler r, List<Uint8List> packets) {
  var last = PftpFeed.more;
  for (final p in packets) {
    last = r.feed(p);
  }
  return last;
}

/// Top-level length-delimited fields of a protobuf message, by field number.
Map<int, List<int>> _fields(List<int> b) {
  final out = <int, List<int>>{};
  var i = 0;
  int varint() {
    var v = 0, shift = 0;
    while (true) {
      final x = b[i++];
      v |= (x & 0x7F) << shift;
      if (x & 0x80 == 0) return v;
      shift += 7;
    }
  }

  while (i < b.length) {
    final tag = varint();
    final field = tag >> 3;
    switch (tag & 7) {
      case 0:
        out[field] = [varint()];
      case 2:
        final n = varint();
        out[field] = b.sublist(i, i + n);
        i += n;
      case 5:
        out[field] = b.sublist(i, i + 4);
        i += 4;
      default:
        throw StateError('wire type');
    }
  }
  return out;
}

void main() {
  test('GET request is length-prefixed protobuf', () {
    final req = pftpGetRequest('/U/0/');
    // op = 08 00 12 05 "/U/0/"  -> 9 bytes
    expect(req.sublist(0, 2), [9, 0]);
    expect(req.sublist(2, 6), [0x08, 0x00, 0x12, 0x05]);
    expect(String.fromCharCodes(req.sublist(6)), '/U/0/');
  });

  test('a short request is one LAST packet, seq 0', () {
    final frames = pftpFrames(pftpGetRequest('/U/0/'), 20);
    expect(frames, hasLength(1));
    expect(frames[0][0], 0x02); // next 0, status last, seq 0
  });

  test('a long message splits with a ring sequence and next bit', () {
    final msg = Uint8List.fromList(List.generate(100, (i) => i));
    final frames = pftpFrames(msg, 10); // 9 payload bytes per packet
    expect(frames, hasLength(12));
    expect(frames[0][0], 0x06); // first, more, seq 0
    expect(frames[1][0], 0x17); // next, more, seq 1
    expect(frames[11][0], (11 << 4) | 1 | 2); // next, last, seq 11
    expect(frames.every((p) => p.length <= 10), isTrue);
    // the sequence ring wraps at 16
    final long = pftpFrames(Uint8List(200), 6);
    expect((long[16][0] >> 4) & 0x0F, 0);
  });

  test('frames reassemble to the original message', () {
    final msg = Uint8List.fromList(List.generate(250, (i) => i & 0xFF));
    final r = PftpReassembler();
    expect(_feedAll(r, pftpFrames(msg, 20)), PftpFeed.done);
    expect(r.message, msg);
  });

  test('an out-of-sequence packet is broken, not guessed at', () {
    final frames = pftpFrames(Uint8List(60), 20);
    final r = PftpReassembler();
    expect(r.feed(frames[0]), PftpFeed.more);
    expect(r.feed(frames[2]), PftpFeed.broken); // skipped frames[1]
  });

  test('a first packet claiming to be a continuation is broken', () {
    expect(PftpReassembler().feed([0x13, 1]), PftpFeed.broken);
  });

  test('status 0 with code 0 is an empty success', () {
    final r = PftpReassembler();
    expect(r.feed([0x00, 0x00, 0x00]), PftpFeed.done);
    expect(r.message, isEmpty);
  });

  test('status 0 with a code is the device refusing', () {
    final r = PftpReassembler();
    expect(r.feed([0x00, 0x67, 0x00]), PftpFeed.error);
    expect(r.errorCode, 0x67);
  });

  test('empty and truncated packets are broken', () {
    expect(PftpReassembler().feed([]), PftpFeed.broken);
    expect(PftpReassembler().feed([0x00, 0x01]), PftpFeed.broken);
  });

  test('directory listing decodes names and sizes, skips dates', () {
    // entry 1: name "SLEEP/" size 0 ; entry 2: name "X.BPB" size 300 + a
    // length-delimited field 3 (a date) that must be skipped.
    final e1 = [0x0A, 6, ...'SLEEP/'.codeUnits, 0x10, 0];
    final e2 = [
      0x0A, 5, ...'X.BPB'.codeUnits,
      0x10, 0xAC, 0x02, // 300
      0x1A, 2, 0x08, 0x01, // field 3, skipped
    ];
    final dir = [0x0A, e1.length, ...e1, 0x0A, e2.length, ...e2];
    final list = parsePftpDirectory(dir)!;
    expect(list.map((e) => e.name), ['SLEEP/', 'X.BPB']);
    expect(list.map((e) => e.size), [0, 300]);
    expect(list[0].isDirectory, isTrue);
    expect(list[1].isDirectory, isFalse);
  });

  test('an empty directory is an empty list, garbage is null', () {
    expect(parsePftpDirectory([]), isEmpty);
    expect(parsePftpDirectory([0x0A, 9, 1, 2]), isNull); // runs off the end
    expect(parsePftpDirectory([0x0A, 2, 0x10, 5]), isNull); // entry, no name
    expect(parsePftpDirectory([0xFF]), isNull); // truncated tag
  });

  test('PUT request carries the file after the header', () {
    final req = pftpPutRequest('/A', [9, 8, 7]);
    // op = 08 01 12 02 '/' 'A'  -> 6 bytes
    expect(req, [6, 0, 0x08, 0x01, 0x12, 0x02, 0x2F, 0x41, 9, 8, 7]);
  });

  test('query message sets the top bit and keeps the id', () {
    expect(pftpQueryMessage(3), [0x03, 0x80]);
    expect(pftpQueryMessage(1, [5]), [0x01, 0x80, 5]);
    expect(pftpQueryMessage(0x123), [0x23, 0x81]);
    expect(() => pftpQueryMessage(0x8000), throwsA(isA<PftpException>()));
  });

  test('set-local-time params are date, time, offset', () {
    final b = pftpSetLocalTimeParams(DateTime(2026, 12, 5, 10, 30, 15), 330);
    expect(b, [
      0x0A, 7, 0x08, 0xEA, 0x0F, 0x10, 0x0C, 0x18, 0x05, // 2026-12-05
      0x12, 6, 0x08, 0x0A, 0x10, 0x1E, 0x18, 0x0F, // 10:30:15
      0x18, 0xCA, 0x02, // +330
    ]);
  });

  test('a negative offset terminates and sign-extends to ten bytes', () {
    final b = pftpSetLocalTimeParams(DateTime(2026, 1, 2, 3, 4, 5), -300);
    final tz = b.sublist(b.length - 11);
    expect(tz.first, 0x18);
    expect(tz.last, 0x01);
    expect(tz.sublist(1, 10).every((x) => x & 0x80 != 0), isTrue);
  });

  test('set-system-time params carry the trusted flag', () {
    final b = pftpSetSystemTimeParams(DateTime.utc(2026, 12, 5, 4, 0, 0));
    expect(b.sublist(b.length - 2), [0x18, 0x01]);
    final u = pftpSetSystemTimeParams(DateTime.utc(2026, 12, 5),
        trusted: false);
    expect(u.sublist(u.length - 2), [0x18, 0x00]);
  });

  test('physical data lays out each field and omits what it was not given', () {
    final now = DateTime.utc(2026, 12, 5, 4, 0, 0);
    final b = pftpUserPhysData(
      birthDate: DateTime(1995, 6, 15),
      sex: PftpSex.female,
      now: now,
      weightKg: 70.5,
      heightCm: 175,
      sleepGoalMinutes: 480,
    );
    final f = _fields(b);
    // birthday: {1: date{y,m,d}, 2: stamp}
    final birthday = _fields(f[1]!);
    expect(_fields(birthday[1]!), {1: [1995], 2: [6], 3: [15]});
    expect(_fields(f[2]!)[1], [2]); // female
    final w = _fields(f[3]!)[1]!;
    expect(ByteData.sublistView(Uint8List.fromList(w))
        .getFloat32(0, Endian.little), 70.5);
    expect(_fields(f[4]!)[1], isNotNull);
    expect(f.containsKey(5), isFalse); // hrMax not given, not guessed
    expect(f.containsKey(6), isFalse);
    expect(f.containsKey(10), isFalse);
    expect(_fields(f[17]!)[1], [480]); // sleep goal minutes
    expect(f.containsKey(100), isTrue); // last_modified
  });

  test('notification message is the id then the params', () {
    expect(pftpNotificationMessage(kPftpNotifStartSync), [0]);
    expect(pftpNotificationMessage(kPftpNotifStopSync,
        pftpStopSyncParams(completed: true)), [1, 0x08, 0x01]);
  });

  test('user identifier carries a ten-byte master id; first-time-use read', () {
    final id = pftpUserIdentifier(DateTime.utc(2026, 12, 5, 4));
    expect(id.sublist(0, 11), [
      0x08, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01,
    ]);
    expect(pftpUserIdHasMaster(id), isTrue);
    // a file with only the timestamp has no master id
    expect(pftpUserIdHasMaster(id.sublist(11)), isFalse);
    expect(pftpUserIdHasMaster([]), isFalse);
    expect(pftpUserIdHasMaster([0x08]), isNull); // truncated
  });

  test('a device that never says last cannot grow the buffer without end', () {
    final r = PftpReassembler();
    final chunk = List<int>.filled(19, 7);
    var seq = 0;
    var first = true;
    var res = PftpFeed.more;
    for (var i = 0; i < kPftpMaxMessageBytes ~/ 19 + 2 && res == PftpFeed.more; i++) {
      final h = (first ? 0 : 1) | (3 << 1) | (seq << 4);
      res = r.feed([h, ...chunk]);
      seq = (seq + 1) & 0x0F;
      first = false;
    }
    expect(res, PftpFeed.broken);
  });

  test('a user id whose field 1 is not a varint has no master id', () {
    expect(pftpUserIdHasMaster([0x0A, 0x01, 0x00]), isFalse);
    expect(pftpUserIdHasMaster(pftpUserIdentifier(DateTime.utc(2026, 12, 5))),
        isTrue);
  });
}
