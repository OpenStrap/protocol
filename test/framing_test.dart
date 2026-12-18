// Framing / CRC / ACK / INIT byte-exactness — ported from the edge protocol_test.dart.

import 'dart:typed_data';

import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

String _hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  group('framing + CRC (INIT byte-exactness)', () {
    // Hardware-verified INIT bytes. Matching them validates buildFrame, crc8, crc32.
    const expected = [
      'aa0800a823002300ada86a2d',
      'aa0800a823014c00f2b5cdce',
      'aa0800a823022200824df537',
      'aa0800a823034301c54dd63d',
      'aa0800a823041600c7c25288',
    ];
    test('5-packet INIT regenerates byte-for-byte', () {
      for (int i = 0; i < expected.length; i++) {
        expect(_hex(initPackets[i]), expected[i], reason: 'INIT seq$i');
      }
    });

    test('round-trip: parseFrame(buildCommand(...)) is valid', () {
      final raw = buildCommand(0, Cmd.getHelloHarvard, const [0x00]);
      final f = parseFrame(raw);
      expect(f, isNotNull);
      expect(f!.crc8Ok, isTrue);
      expect(f.crc32Ok, isTrue);
      expect(f.packetType, PacketType.command);
      expect(f.opcode, Cmd.getHelloHarvard);
    });
  });

  group('SET_ALARM (cmdSetAlarm)', () {
    test('round-trip: valid frame, CRCs ok, opcode 0x42, epoch decodes back', () {
      const epoch = 1735689600; // 2025-01-01T00:00:00Z, a plausible alarm time
      const seq = 9;
      final when = DateTime.fromMillisecondsSinceEpoch(epoch * 1000);
      final raw = cmdSetAlarm(seq, when);
      final f = parseFrame(raw);
      expect(f, isNotNull);
      expect(f!.crc8Ok, isTrue);
      expect(f.crc32Ok, isTrue);
      expect(f.packetType, PacketType.command);
      expect(f.opcode, Cmd.setAlarmTime);
      expect(f.inner[1], seq);
      // Rich form: [0x04][index][u32 epoch LE][u16 subsec LE][12-byte pattern].
      expect(f.inner[3], 0x04); // rich-form marker (the form that fires)
      expect(f.inner[4], 0x00); // gen4 default slot — the one a WHOOP 4 fires
      final bd =
          f.inner.buffer.asByteData(f.inner.offsetInBytes, f.inner.length);
      expect(bd.getUint32(5, Endian.little), epoch);
      expect(bd.getUint16(9, Endian.little), 0); // subsec (whole-second alarm)
      // Trailing 12 bytes are the haptic pattern (default buzz).
      expect(f.inner.sublist(11, 23), kDefaultAlarmHaptics);
    });

    test('SET_ALARM is NOT in dangerousCmds (normal user action)', () {
      expect(dangerousCmds.contains(Cmd.setAlarmTime), isFalse);
    });
  });

  group('batch ACK (the fragile breaking point)', () {
    test('ACK has the exact 12-byte inner shape [0x23][seq][0x17][0x01]+token', () {
      final token = List<int>.generate(8, (i) => i + 1);
      final raw = buildBatchAck(5, token);
      final f = parseFrame(raw)!;
      expect(f.crc8Ok && f.crc32Ok, isTrue);
      expect(f.inner.sublist(0, 4),
          [PacketType.command, 5, Cmd.historicalDataResult, revision1]);
      expect(f.inner.sublist(4, 12), token);
    });

    test('token must be 8 bytes', () {
      expect(() => buildBatchAck(5, [1, 2, 3]), throwsArgumentError);
    });

    test('parseMetadata extracts token inner[13:21] from a HistoryEnd marker', () {
      final inner = List<int>.filled(21, 0);
      inner[0] = PacketType.metadata;
      inner[1] = 0;
      inner[2] = SyncMeta.historyEnd;
      final token = [9, 8, 7, 6, 5, 4, 3, 2];
      for (int i = 0; i < 8; i++) {
        inner[13 + i] = token[i];
      }
      final m = parseMetadata(Uint8List.fromList(inner));
      expect(m, isNotNull);
      expect(m!.sub, SyncMeta.historyEnd);
      expect(m.token, token);
    });

    test('END→ACK round-trip: the 8-byte token is echoed VERBATIM (cursor fix)', () {
      // A full framed HISTORY_END (the band advances + trims its read cursor on the
      // ACK, but ONLY if the token we echo is the band's own continuation token).
      // metadata.data[10:18] == frame[17:25] == inner[13:21]. Build a real frame,
      // parse the token, ACK it, and assert the ACK carries those exact 8 bytes —
      // a verbatim echo. A wrong slice / mangled echo is the "Groundhog Day" cursor
      // bug (the band re-floods the same history on the next connect).
      final token = [0xDE, 0xAD, 0xBE, 0xEF, 0x11, 0x22, 0x33, 0x44];
      final metaInner = List<int>.filled(21, 0)
        ..[0] = PacketType.metadata
        ..[1] = 7 // arbitrary seq on the marker
        ..[2] = SyncMeta.historyEnd;
      for (int i = 0; i < 8; i++) {
        metaInner[13 + i] = token[i];
      }
      final endFrame = buildFrame(metaInner);
      // frame[17:25] is the metadata.data[10:18] slice the band acks verbatim.
      expect(endFrame.sublist(17, 25), token);

      final parsed = parseFrame(endFrame)!;
      final m = parseMetadata(parsed.inner)!;
      expect(m.token, token);

      final ack = buildBatchAck(5, m.token!);
      final af = parseFrame(ack)!;
      expect(af.crc8Ok && af.crc32Ok, isTrue);
      // [0x23][seq=5][0x17][0x01] + the verbatim token.
      expect(af.inner.sublist(0, 4),
          [PacketType.command, 5, Cmd.historicalDataResult, revision1]);
      expect(af.inner.sublist(4, 12), token);
    });
  });

  group('FrameReassembler (length-based, never reset on 0xAA)', () {
    test('carves multiple frames from a single chunk', () {
      final a = buildCommand(0, Cmd.getHelloHarvard, const [0x00]);
      final b = buildBatchAck(1, List<int>.generate(8, (i) => 0xAA)); // token full of SOF
      final stream = <int>[...a, ...b];
      final re = FrameReassembler();
      final frames = re.feed(stream);
      expect(frames.length, 2);
      expect(frames.every((f) => f.valid), isTrue,
          reason: '0xAA-laden payload must not break length-based reassembly');
    });

    test('reassembles across split BLE notification boundaries', () {
      final a = buildCommand(2, Cmd.getDataRange, const [0x00]);
      final re = FrameReassembler();
      final first = re.feed(a.sublist(0, 3));
      expect(first, isEmpty);
      final rest = re.feed(a.sublist(3));
      expect(rest.length, 1);
      expect(rest.first.valid, isTrue);
    });

    test('a corrupted length byte does not swallow the frame behind it', () {
      final a = buildCommand(3, Cmd.getDataRange, List<int>.filled(64, 0x11));
      final b = buildCommand(4, Cmd.getHelloHarvard, const [0x00]);
      final stream = <int>[...a, ...b];
      // Flip one bit in the low length byte. crc8 no longer matches, so the
      // declared length must not be trusted.
      stream[1] ^= 0x01;

      final re = FrameReassembler();
      final frames = re.feed(stream);

      expect(re.resyncs, greaterThan(0), reason: 'bad length must force a resync');
      expect(frames.length, 1, reason: 'the intact second frame must survive');
      expect(frames.single.valid, isTrue);
      expect(frames.single.seq, 4);
    });

    test('a dropped byte costs one frame, not the rest of the stream', () {
      final a = buildCommand(5, Cmd.getDataRange, List<int>.filled(32, 0x22));
      final b = buildCommand(6, Cmd.getHelloHarvard, const [0x00]);
      final stream = <int>[...a, ...b]..removeAt(2); // drop a length byte

      final re = FrameReassembler();
      final frames = re.feed(stream);

      expect(frames.map((f) => f.seq), contains(6));
      expect(frames.every((f) => f.valid), isTrue);
    });

    // The band sends HISTORY_END and then waits for the ACK, so nothing
    // arrives behind it to complete a truncated frame ahead of it.
    List<int> historyEnd(int seq) {
      final inner = List<int>.filled(21, 0)
        ..[0] = PacketType.metadata
        ..[1] = seq
        ..[2] = SyncMeta.historyEnd;
      for (int i = 0; i < 8; i++) {
        inner[13 + i] = 0x50 + i;
      }
      return buildFrame(inner);
    }

    test('by default a HISTORY_END behind a truncated frame stays held', () {
      final data = buildFrame(
          [PacketType.historicalData, 1, 0x18, ...List<int>.filled(93, 0x33)]);
      final re = FrameReassembler();
      expect(re.feed(data).single.valid, isTrue);
      expect(re.feed(data.sublist(0, 44)), isEmpty);
      expect(re.feed(historyEnd(2)), isEmpty,
          reason: 'delivering the END would let it be ACKed, and the band '
              'would trim the record that never arrived');
      expect(re.truncations, 0);
    });

    test('a lost notification does not hold the HISTORY_END behind it '
        'when give-up is on', () {
      final data = buildFrame(
          [PacketType.historicalData, 1, 0x18, ...List<int>.filled(93, 0x33)]);
      expect(data.length, 104);
      final end = historyEnd(2);

      final re = FrameReassembler(giveUpTruncatedFrames: true);
      expect(re.feed(data).single.valid, isTrue);
      // Only the first notification of the next data frame arrives.
      expect(re.feed(data.sublist(0, 44)), isEmpty);
      final frames = re.feed(end);

      expect(frames.length, 2);
      expect(frames.first.valid, isFalse,
          reason: 'the truncated frame must still count as a lost frame');
      expect(frames.first.truncated, isTrue,
          reason: 'the END that follows covers a record that never arrived, '
              'so the caller has to be able to tell this apart from noise');
      expect(re.truncations, 1);
      expect(re.lostFrames, 1);
      expect(frames.last.valid, isTrue);
      expect(frames.last.truncated, isFalse);
      expect(frames.last.packetType, PacketType.metadata);
      expect(parseMetadata(frames.last.inner)!.token,
          [0x50, 0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x57]);
      expect(re.feed(historyEnd(3)).single.seq, 3,
          reason: 'nothing stale is left in the buffer');
    });

    test('a partial frame still waits when nothing complete sits inside it', () {
      final data = buildFrame(
          [PacketType.historicalData, 1, 0x18, ...List<int>.filled(93, 0xAA)]);
      final re = FrameReassembler(giveUpTruncatedFrames: true);
      expect(re.feed(data.sublist(0, 60)), isEmpty);
      final frames = re.feed(data.sublist(60));
      expect(frames.single.valid, isTrue);
      expect(re.resyncs, 0);
      expect(re.truncations, 0);
    });

    test('give-up finds a real frame that starts inside a phantom header',
        () {
      // A phantom header (passes crc8, declares a long length) whose last
      // byte is the SOF of a real frame.
      late int lo, hi;
      search:
      for (hi = 0; hi < 16; hi++) {
        for (lo = 0; lo < 256; lo++) {
          if ((lo | hi << 8) >= 64 && crc8([lo, hi]) == 0xAA) break search;
        }
      }
      final inner = buildFrame([PacketType.event, 1, 0x05, 0, 0, 0, 0, 0]);
      expect(inner.first, 0xAA);
      final re = FrameReassembler(giveUpTruncatedFrames: true);
      final frames = re.feed([0xAA, lo, hi, ...inner]);
      expect(frames.length, 2);
      expect(frames.first.truncated, isTrue);
      expect(frames.first.inner, isEmpty);
      expect(frames.last.valid, isTrue,
          reason: 'the real frame must not be swallowed by the phantom span');
      expect(re.truncations, 1);
    });

    test('a frame with a corrupt payload is not reported as truncated', () {
      final data = buildFrame(
          [PacketType.historicalData, 1, 0x18, ...List<int>.filled(93, 0x33)]);
      data[20] ^= 0xFF;
      final re = FrameReassembler();
      final f = re.feed(data).single;
      expect(f.valid, isFalse);
      expect(f.truncated, isFalse);
      expect(re.truncations, 0);
      expect(re.lostFrames, 1,
          reason: 'a corrupt record is just as lost as a truncated one');
    });

    test('a notification lost inside a non-final frame counts as lost', () {
      List<int> rec(int seq) => buildFrame([
            PacketType.historicalData,
            seq,
            0x18,
            ...List<int>.filled(93, 0x30 + seq)
          ]);
      final a = rec(1), b = rec(2), c = rec(3);
      final stream = <int>[...a, ...b.sublist(0, 44), ...b.sublist(64), ...c,
          ...historyEnd(4)];
      final re = FrameReassembler();
      final frames = re.feed(stream);
      expect(frames.where((f) => !f.valid), isNotEmpty);
      expect(frames.any((f) => f.truncated), isFalse);
      expect(re.lostFrames, greaterThan(0),
          reason: 'the END after this burst covers a record that never '
              'arrived, so the caller must be able to see the loss');
      re.reset();
      expect(re.lostFrames, 0);
    });
  });

  group('dangerousCmds (enforced never-send set)', () {
    test('includes the confirmed gen5 brick trio 0x8E/0x8F/0x90', () {
      expect(dangerousCmds.containsAll(<int>{0x8E, 0x8F, 0x90}), isTrue);
    });

    test('keeps the gen4-empirical device-update trio + destructive singles', () {
      expect(
        dangerousCmds,
        containsAll(<int>[
          Cmd.startUpdateLoad,
          Cmd.loadUpdateData,
          Cmd.processUpdateImage,
          Cmd.forceTrim,
          Cmd.rebootStrap,
          Cmd.powerCycleStrap,
          Cmd.togglePersistentR21,
        ]),
      );
    });

    test('every OpcodeSafety.destructive opcode is in dangerousCmds', () {
      expect(dangerousCmds.containsAll(OpcodeSafety.destructive), isTrue);
    });

    test('OpcodeSafety.destructive gen5 opcodes (142-144) are actually enforced', () {
      final gen5Destructive =
          OpcodeSafety.destructive.where((o) => o >= 142).toSet();
      expect(gen5Destructive, {142, 143, 144});
      expect(dangerousCmds.containsAll(gen5Destructive), isTrue,
          reason: 'classification-only set must be blocked by the enforced set');
    });
  });

  group('frame-rev-2 hardening', () {
    test('gen5 rev-2 frame passes CRC but is flagged non-decodable', () {
      final raw = Uint8List.fromList(
          buildCommand(3, Cmd.getHello, const [0x01], BandProfile.gen5));

      final rev1 = parseFrame(raw, profile: BandProfile.gen5)!;
      expect(rev1.valid, isTrue);
      expect(rev1.frameRevOk, isTrue);
      expect(rev1.decodable, isTrue);

      // Forge a rev-2 frame: bump the header revision byte (header[1]) and fix
      // the header crc16 so the header-integrity check still passes — i.e. the
      // frame stays .valid, exactly the latent case that used to mis-decode.
      raw[1] = 0x02;
      final c = crc16Modbus(raw.sublist(0, 6));
      raw[6] = c & 0xFF;
      raw[7] = (c >> 8) & 0xFF;

      final rev2 = parseFrame(raw, profile: BandProfile.gen5)!;
      expect(rev2.valid, isTrue, reason: 'both CRCs still pass');
      expect(rev2.frameRevOk, isFalse, reason: 'revision byte 0x02 is not rev-1');
      expect(rev2.decodable, isFalse,
          reason: 'surfaced, not silently decoded as rev-1');
    });

    test('gen4 has no revision byte and is always treated as rev-1', () {
      final f = parseFrame(buildCommand(0, Cmd.getHelloHarvard, const [0x00]))!;
      expect(f.frameRevOk, isTrue);
      expect(f.decodable, isTrue);
    });

    test('decodeFrame surfaces a rev-2 frame instead of decoding rev-1 fields', () {
      final raw = Uint8List.fromList(
          buildCommand(3, Cmd.getHello, const [0x01], BandProfile.gen5));
      raw[1] = 0x02; // bump frame revision
      final c = crc16Modbus(raw.sublist(0, 6)); // keep header CRC valid
      raw[6] = c & 0xFF;
      raw[7] = (c >> 8) & 0xFF;

      final f = parseFrame(raw, profile: BandProfile.gen5)!;
      expect(f.valid, isTrue);
      final d = decodeFrame(f, profile: BandProfile.gen5);
      expect(d.kind, 'unsupported_frame_rev',
          reason: 'must not be decoded with rev-1 offsets');
    });
  });
}
