import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('mi scale history writes: request, send, stop only', () {
    expect(miScaleHistoryWriteAllowed([0x01, 0, 0, 0, 0]), isTrue);
    expect(miScaleHistoryWriteAllowed([0x03]), isTrue);
    expect(miScaleHistoryWriteAllowed([0x04]), isFalse);
    expect(miScaleHistoryWriteAllowed([0x00]), isFalse);
    expect(miScaleHistoryWriteAllowed([]), isFalse);
  });

  test('colmi crc parts name both values of a bad reply', () {
    final payload = [1, 2, 3];
    final want = crc16Modbus(payload);
    final bad = [0xbc, 0x27, 3, 0, 0x34, 0x12, ...payload];
    expect(colmiBigDataCrcOk(bad), isFalse);
    final parts = colmiBigDataCrcParts(bad)!;
    expect(parts.got, 0x1234);
    expect(parts.want, want);
    expect(colmiBigDataCrcParts([0xbc, 0x27, 9, 0, 0, 0, 1]), isNull);
  });

  test('pebble ppogatt header, ack and reset reply', () {
    final h = pebblePpogattHeader((5 << 3) | kPebblePpogattCmdData);
    expect((h.cmd, h.serial), (kPebblePpogattCmdData, 5));
    expect(pebblePpogattAck(5), [(5 << 3) | 1]);
    expect(pebblePpogattResetReply(negotiated: true), [0x03, 0x19, 0x19]);
    expect(pebblePpogattResetReply(negotiated: false), [0x03]);
  });

  test('r10 record test reads the record-type byte', () {
    expect(isR10Record('2b0a00'), isTrue);
    expect(isR10Record(' 2b0a00 '), isTrue);
    expect(isR10Record('2b1800'), isFalse);
    expect(isR10Record('2b'), isFalse);
    expect(isR10Record('2bzz'), isFalse);
    expect(isR10Record('2b+a00'), isFalse);
  });

  String eventHex(int epoch,
      {String head = '30003800', int bodyLen = 8, int rev = 1}) {
    String le(int v, int n) => List.generate(
            n, (i) => ((v >> (8 * i)) & 255).toRadixString(16).padLeft(2, '0'))
        .join();
    // [type][seq][id u16][ts u32][subsec u16][body len u16][rev][epoch u32]...
    return '$head${le(1800000000, 4)}${le(0, 2)}${le(bodyLen, 2)}'
        '${le(rev, 1)}${le(epoch, 4)}${le(0, 3)}';
  }

  test('alarm set event epoch (56) needs the event, the id and a real body', () {
    const epoch = 1800000000;
    expect(alarmSetEventEpoch(eventHex(epoch)), epoch);
    expect(alarmSetEventEpoch(' ${eventHex(epoch)} '), epoch);
    expect(alarmSetEventEpoch(eventHex(100)), isNull, reason: 'not an epoch');
    // id 0x0138 only matches in the low byte
    expect(alarmSetEventEpoch(eventHex(epoch, head: '30003801')), isNull);
    // a command reply that shares the id bytes
    expect(alarmSetEventEpoch(eventHex(epoch, head: '24003800')), isNull);
    // a declared body too short to hold the revision and the epoch
    expect(alarmSetEventEpoch(eventHex(epoch, bodyLen: 0)), isNull);
    expect(alarmSetEventEpoch(eventHex(epoch, bodyLen: 4)), isNull);
    expect(alarmSetEventEpoch('zz'), isNull);
  });

  test('SET_ALARM_TIME reply echo', () {
    const epoch = 1800000000;
    final inner = [0x24, 1, 0x42, 1, 0, 1, epoch & 255, (epoch >> 8) & 255,
      (epoch >> 16) & 255, (epoch >> 24) & 255, 0, 0];
    expect(setAlarmReplyEchoEpoch(inner), epoch);
    inner[5] = 2;
    expect(setAlarmReplyEchoEpoch(inner), isNull);
  });
}
