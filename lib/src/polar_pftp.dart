// Polar's file-transfer protocol (PFTP) over BLE, as a pure codec: the request
// framing, the response reassembler and the three protobuf shapes a sync needs.
//
// NOTHING HERE HAS MET HARDWARE. It ships EXPERIMENTAL: the layout is pinned by
// the fixtures in `test/polar_pftp_test.dart`, which are built from the wire
// layout, not captured off a device.
//
// WHAT THIS IS. A Polar device that speaks it exposes a small file system
// (`/U/0/...`). A host reads a file or lists a directory with one request
// message and gets the bytes back in a stream of packets on the same
// characteristic. No network, no server: "file transfer" is just the layout.
//
// THE LAYERS, bottom up:
//   packet   one GATT write or notification: a 1-byte header + up to MTU-1 bytes.
//   message  the reassembled bytes. A request is `[u16 LE header length]
//            [protobuf operation]`; a response to GET is the file itself.
//   proto    PbPFtpOperation {1: command, 2: path}; directory {1: entry*},
//            entry {1: name, 2: size, 3-5: dates}.
//
// PACKET HEADER (byte 0):
//   bit 0      next: 0 on the first packet of a message, 1 on every later one
//   bits 1-2   status: 1 last, 3 more, 0 error-or-empty-response
//   bits 4-7   sequence: a 0..15 ring, restarting at 0 for each message
// Status 0 carries a u16 LE error code in bytes 1-2; code 0 means "done, no
// payload".
//
// WHAT IS NOT HERE: connecting, the MTU, bonding, timeouts. Those are the
// host's. This file never touches a radio.

import 'dart:convert';
import 'dart:typed_data';

import 'pb_lite.dart' show pbFields;

/// The PFTP operation commands (`PbPFtpOperation.command`).
const int kPftpCmdGet = 0;
const int kPftpCmdPut = 1;
const int kPftpCmdMerge = 2;
const int kPftpCmdRemove = 3;

/// Packet status values (bits 1-2 of the header byte).
const int kPftpStatusError = 0;
const int kPftpStatusLast = 1;
const int kPftpStatusMore = 3;

/// The host's "stop sending this stream" packet, written when a response goes
/// out of sequence mid-stream.
const List<int> kPftpCancelPacket = <int>[0x00, 0x00, 0x00];

/// The largest header a request message can declare (15 bits).
const int kPftpMaxHeaderLength = 0x7FFF;

/// A PFTP message could not be built or read.
class PftpException implements Exception {
  final String message;

  /// The device's own error code when it sent one, else null.
  final int? code;
  const PftpException(this.message, {this.code});

  @override
  String toString() => 'PftpException($message${code == null ? '' : ', $code'})';
}

/// `PbPFtpOperation` for [command] on [path], as protobuf bytes.
Uint8List pftpOperation(int command, String path) {
  final p = utf8.encode(path);
  final out = BytesBuilder()
    ..addByte(0x08) // field 1, varint
    ..add(_varint(command))
    ..addByte(0x12) // field 2, length-delimited
    ..add(_varint(p.length))
    ..add(p);
  return out.toBytes();
}

/// A GET request for [path], ready to frame: `[u16 LE length][operation]`.
/// Reading a directory is the same request on a path ending in `/`.
Uint8List pftpGetRequest(String path) {
  final op = pftpOperation(kPftpCmdGet, path);
  if (op.length > kPftpMaxHeaderLength) {
    throw const PftpException('request header too long');
  }
  return Uint8List.fromList(<int>[op.length & 0xFF, op.length >> 8, ...op]);
}

/// Splits [message] into packets no longer than [packetSize] bytes, each with
/// its header byte. [packetSize] is the ATT payload the link can carry (the
/// negotiated MTU minus 3), at least 2.
List<Uint8List> pftpFrames(Uint8List message, int packetSize) {
  if (packetSize < 2) throw const PftpException('packet size too small');
  final body = packetSize - 1;
  final packets = <Uint8List>[];
  var seq = 0;
  var off = 0;
  do {
    final left = message.length - off;
    final more = left > body;
    final take = more ? body : left;
    final next = packets.isEmpty ? 0 : 1;
    final status = more ? kPftpStatusMore : kPftpStatusLast;
    final p = Uint8List(1 + take);
    p[0] = next | (status << 1) | (seq << 4);
    p.setRange(1, 1 + take, message, off);
    packets.add(p);
    off += take;
    seq = (seq + 1) & 0x0F;
  } while (off < message.length);
  return packets;
}

/// What one packet did to a [PftpReassembler].
enum PftpFeed {
  /// The message needs more packets.
  more,

  /// The message is complete: read [PftpReassembler.message].
  done,

  /// The device refused: read [PftpReassembler.errorCode].
  error,

  /// The packet was malformed or out of sequence. The host should write
  /// [kPftpCancelPacket] if the stream was mid-flight, and abandon the message.
  broken,
}

/// Reassembles ONE response message from its packets. One instance per
/// request; do not reuse it.
/// The most a reassembled response may grow to. A device that keeps saying
/// "more" never fills memory; the session is broken instead.
const int kPftpMaxMessageBytes = 4 * 1024 * 1024;

class PftpReassembler {
  int _size = 0;
  final BytesBuilder _buf = BytesBuilder(copy: false);
  int _expectSeq = 0;
  bool _first = true;
  int? _error;
  Uint8List? _message;

  /// The reassembled message, set once [feed] has returned [PftpFeed.done].
  Uint8List get message => _message ?? Uint8List(0);

  /// The device's error code, set once [feed] has returned [PftpFeed.error].
  int? get errorCode => _error;

  PftpFeed feed(List<int> packet) {
    if (packet.isEmpty) return PftpFeed.broken;
    final h = packet[0];
    final next = h & 1;
    final status = (h >> 1) & 3;
    final seq = (h >> 4) & 0x0F;
    if (seq != _expectSeq) return PftpFeed.broken;
    if (next != (_first ? 0 : 1)) return PftpFeed.broken;
    _expectSeq = (_expectSeq + 1) & 0x0F;
    _first = false;
    switch (status) {
      case kPftpStatusMore:
      case kPftpStatusLast:
        _size += packet.length - 1;
        if (_size > kPftpMaxMessageBytes) return PftpFeed.broken;
        _buf.add(packet.sublist(1));
        if (status == kPftpStatusMore) return PftpFeed.more;
        _message = _buf.toBytes();
        return PftpFeed.done;
      case kPftpStatusError:
        if (packet.length < 3) return PftpFeed.broken;
        final code = packet[1] | (packet[2] << 8);
        if (code == 0) {
          _message = Uint8List(0);
          return PftpFeed.done;
        }
        _error = code;
        return PftpFeed.error;
      default:
        return PftpFeed.broken;
    }
  }
}

/// Query ids (`PbPFtpQuery`) a host sends with [pftpQueryMessage].
const int kPftpQuerySetSystemTime = 1;
const int kPftpQuerySetLocalTime = 3;

/// Device error code for a path that does not exist. A host treats it as
/// "absent", not as a failure of the session.
const int kPftpErrNoSuchFile = 103;

/// Host-to-device notification ids (sent on the host-to-device characteristic
/// as `[id][params]`, framed like any message).
const int kPftpNotifStartSync = 0;
const int kPftpNotifStopSync = 1;
const int kPftpNotifInitializeSession = 8;
const int kPftpNotifTerminateSession = 9;

/// Query that tells the device a host is about to synchronise.
const int kPftpQueryRequestSynchronization = 13;

/// A notification message: one id byte, then [params].
Uint8List pftpNotificationMessage(int id,
        [List<int> params = const <int>[]]) =>
    Uint8List.fromList(<int>[id & 0xFF, ...params]);

/// `PbPFtpStopSyncParams {1: completed}`.
Uint8List pftpStopSyncParams({required bool completed}) =>
    Uint8List.fromList(_intField(1, completed ? 1 : 0));

/// The file whose master identifier says first-time-use has happened.
const String kPftpUserIdPath = '/U/0/USERID.BPB';

/// `PbUserIdentifier` for [kPftpUserIdPath]: the all-ones master identifier a
/// host with no account writes, and when it was written.
Uint8List pftpUserIdentifier(DateTime now) => Uint8List.fromList(<int>[
      ..._intField(1, -1), // 2^64 - 1, ten bytes
      ..._msgField(100, _pbSystemDateTime(now.toUtc())),
    ]);

/// Whether [bytes] is a `PbUserIdentifier` that carries a master identifier,
/// which is how the device says first-time-use is done. False for a file with
/// none; null when [bytes] is not a message at all.
bool? pftpUserIdHasMaster(List<int> bytes) {
  final f = pbFields(bytes);
  if (f == null) return null;
  // Field 1 must be a varint: a length-delimited field 1 is not an identifier.
  return f.any((x) => x.field == 1 && x.wire == 0);
}

/// The field numbers present at the top level of [bytes], or null if damaged.
Set<int>? pftpTopLevelFields(List<int> bytes) {
  final out = <int>{};
  var i = 0;
  while (i < bytes.length) {
    final tag = _readVarint(bytes, i);
    if (tag == null) return null;
    i = tag.$2;
    final skipped = _skip(bytes, i, tag.$1 & 7);
    if (skipped == null) return null;
    out.add(tag.$1 >> 3);
    i = skipped;
  }
  return out;
}

/// Where the device keeps the user's physical data. Written once at first-time
/// use; the device will not compute activity or sleep until it exists.
const String kPftpPhysDataPath = '/U/0/S/PHYSDATA.BPB';

/// A PUT of [data] to [path], ready to frame: the request header, then the
/// file bytes.
Uint8List pftpPutRequest(String path, List<int> data) {
  final op = pftpOperation(kPftpCmdPut, path);
  if (op.length > kPftpMaxHeaderLength) {
    throw const PftpException('request header too long');
  }
  return Uint8List.fromList(
      <int>[op.length & 0xFF, op.length >> 8, ...op, ...data]);
}

/// A query message: a 2-byte header with the top bit set and [id] in the other
/// 15, then [params]. The reply to a query comes back as an ordinary message.
Uint8List pftpQueryMessage(int id, [List<int> params = const <int>[]]) {
  if (id < 0 || id > 0x7FFF) throw const PftpException('query id out of range');
  return Uint8List.fromList(
      <int>[id & 0xFF, ((id >> 8) & 0x7F) | 0x80, ...params]);
}

/// `PbPFtpSetLocalTimeParams`: the wall-clock time the wearer's day is counted
/// in, plus its offset from UTC in minutes. Fields are taken as given, with no
/// time zone logic here.
Uint8List pftpSetLocalTimeParams(DateTime local, int tzOffsetMinutes) =>
    Uint8List.fromList(<int>[
      ..._msgField(1, _pbDate(local)),
      ..._msgField(2, _pbTime(local)),
      ..._intField(3, tzOffsetMinutes),
    ]);

/// `PbPFtpSetSystemTimeParams`: the UTC instant. [trusted] says the time came
/// from a clock the host believes in (a phone synced to the network is one).
Uint8List pftpSetSystemTimeParams(DateTime utc, {bool trusted = true}) =>
    Uint8List.fromList(<int>[
      ..._msgField(1, _pbDate(utc)),
      ..._msgField(2, _pbTime(utc)),
      ..._intField(3, trusted ? 1 : 0),
    ]);

/// The user's sex as the device wants it. The device's own word for it is
/// "gender"; it is meant to be biological sex.
enum PftpSex { male, female }

/// `PbUserPhysData` for the first-time-use PUT to [kPftpPhysDataPath].
///
/// [now] stamps every field's `last_modified` (UTC). Heights are centimetres,
/// weights kilograms, heart rates bpm, [sleepGoalMinutes] minutes. The three
/// numbers a host rarely knows ([hrMax], [hrRest], [vo2Max]) are optional and
/// omitted when null rather than guessed; the device then uses its own
/// defaults.
Uint8List pftpUserPhysData({
  required DateTime birthDate,
  required PftpSex sex,
  required DateTime now,
  double? weightKg,
  double? heightCm,
  int? hrMax,
  int? hrRest,
  int? vo2Max,
  int? sleepGoalMinutes,
}) {
  final stamp = _pbSystemDateTime(now.toUtc());
  // Every physical value is `{1: value, 2: last_modified}`; [first] is field 1
  // already encoded in whatever shape that value takes.
  List<int> valued(List<int> first) =>
      <int>[...first, ..._msgField(2, stamp)];
  return Uint8List.fromList(<int>[
    ..._msgField(1, valued(_msgField(1, _pbDate(birthDate)))),
    ..._msgField(2, valued(_intField(1, sex == PftpSex.male ? 1 : 2))),
    if (weightKg != null) ..._msgField(3, valued(_floatField1(weightKg))),
    if (heightCm != null) ..._msgField(4, valued(_floatField1(heightCm))),
    if (hrMax != null) ..._msgField(5, valued(_intField(1, hrMax))),
    if (hrRest != null) ..._msgField(6, valued(_intField(1, hrRest))),
    if (vo2Max != null) ..._msgField(10, valued(_intField(1, vo2Max))),
    if (sleepGoalMinutes != null)
      ..._msgField(17, <int>[
        ..._intField(1, sleepGoalMinutes),
        ..._msgField(2, stamp),
      ]),
    ..._msgField(100, stamp),
  ]);
}

List<int> _pbDate(DateTime d) => <int>[
      ..._intField(1, d.year),
      ..._intField(2, d.month),
      ..._intField(3, d.day),
    ];

List<int> _pbTime(DateTime d) => <int>[
      ..._intField(1, d.hour),
      ..._intField(2, d.minute),
      ..._intField(3, d.second),
    ];

List<int> _pbSystemDateTime(DateTime utc) => <int>[
      ..._msgField(1, _pbDate(utc)),
      ..._msgField(2, _pbTime(utc)),
      ..._intField(3, 1), // trusted
    ];

List<int> _intField(int field, int v) =>
    <int>[..._varint(field << 3), ..._varint(v)];

List<int> _msgField(int field, List<int> body) =>
    <int>[..._varint((field << 3) | 2), ..._varint(body.length), ...body];

/// Field 1, wire type 5 (32-bit), little-endian float.
List<int> _floatField1(double v) {
  final b = ByteData(4)..setFloat32(0, v, Endian.little);
  return <int>[0x0D, ...b.buffer.asUint8List()];
}

/// One entry of a directory listing.
class PftpEntry {
  final String name;

  /// Size in bytes; 0 for a directory.
  final int size;
  const PftpEntry(this.name, this.size);

  bool get isDirectory => name.endsWith('/');

  @override
  String toString() => 'PftpEntry($name, $size)';
}

/// Decodes a directory listing (`PbPFtpDirectory`). Returns null when [bytes]
/// is not one: a truncated field, a bad tag, or an entry without a name.
List<PftpEntry>? parsePftpDirectory(List<int> bytes) {
  final entries = <PftpEntry>[];
  var i = 0;
  while (i < bytes.length) {
    final tag = _readVarint(bytes, i);
    if (tag == null) return null;
    i = tag.$2;
    final field = tag.$1 >> 3;
    final wire = tag.$1 & 7;
    if (field == 1 && wire == 2) {
      final len = _readVarint(bytes, i);
      if (len == null) return null;
      i = len.$2;
      if (i + len.$1 > bytes.length) return null;
      final e = _parseEntry(bytes.sublist(i, i + len.$1));
      if (e == null) return null;
      entries.add(e);
      i += len.$1;
    } else {
      final skipped = _skip(bytes, i, wire);
      if (skipped == null) return null;
      i = skipped;
    }
  }
  return entries;
}

PftpEntry? _parseEntry(List<int> b) {
  String? name;
  var size = 0;
  var i = 0;
  while (i < b.length) {
    final tag = _readVarint(b, i);
    if (tag == null) return null;
    i = tag.$2;
    final field = tag.$1 >> 3;
    final wire = tag.$1 & 7;
    if (field == 1 && wire == 2) {
      final len = _readVarint(b, i);
      if (len == null || len.$2 + len.$1 > b.length) return null;
      name = utf8.decode(b.sublist(len.$2, len.$2 + len.$1),
          allowMalformed: true);
      i = len.$2 + len.$1;
    } else if (field == 2 && wire == 0) {
      final v = _readVarint(b, i);
      if (v == null) return null;
      size = v.$1;
      i = v.$2;
    } else {
      final skipped = _skip(b, i, wire);
      if (skipped == null) return null;
      i = skipped;
    }
  }
  return name == null ? null : PftpEntry(name, size);
}

/// Index after a field of wire type [wire] starting at [i], or null if it runs
/// off the end or is a type this decoder does not read.
int? _skip(List<int> b, int i, int wire) {
  switch (wire) {
    case 0:
      final v = _readVarint(b, i);
      return v?.$2;
    case 1:
      return i + 8 <= b.length ? i + 8 : null;
    case 2:
      final len = _readVarint(b, i);
      if (len == null || len.$2 + len.$1 > b.length) return null;
      return len.$2 + len.$1;
    case 5:
      return i + 4 <= b.length ? i + 4 : null;
    default:
      return null;
  }
}

/// (value, next index), or null on a truncated or over-long varint. Reads up to
/// 64 bits (a ten-byte varint is how a negative or all-ones value is sent).
(int, int)? _readVarint(List<int> b, int i) {
  var v = 0;
  for (var shift = 0; shift < 64; shift += 7) {
    if (i >= b.length) return null;
    final byte = b[i++];
    v |= (byte & 0x7F) << shift;
    if (byte & 0x80 == 0) return (v, i);
  }
  return null;
}

List<int> _varint(int v) {
  final out = <int>[];
  // `>>>` so a negative value (a time zone west of UTC) runs out after 10
  // bytes, the way protobuf sign-extends an int32.
  while ((v & ~0x7F) != 0) {
    out.add((v & 0x7F) | 0x80);
    v >>>= 7;
  }
  out.add(v);
  return out;
}
