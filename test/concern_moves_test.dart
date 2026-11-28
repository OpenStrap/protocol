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
    expect(isR10Record('2b1800'), isFalse);
    expect(isR10Record('2b'), isFalse);
    expect(isR10Record('2bzz'), isFalse);
  });

  test('alarm set event epoch (56) and SET_ALARM_TIME reply echo', () {
    // body: u32 LE at hex offset 26..34 of an event-56 inner
    String hex(int e) {
      final b = [e & 255, (e >> 8) & 255, (e >> 16) & 255, (e >> 24) & 255]
          .map((x) => x.toRadixString(16).padLeft(2, '0'))
          .join();
      return '30${'00'}38${'00' * 10}$b';
    }
    const epoch = 1800000000;
    expect(alarmSetEventEpoch(hex(epoch)), epoch);
    expect(alarmSetEventEpoch(hex(100)), isNull);
    expect(alarmSetEventEpoch('30003900'), isNull);
    final inner = [0x24, 1, 0x42, 1, 0, 1, epoch & 255, (epoch >> 8) & 255,
      (epoch >> 16) & 255, (epoch >> 24) & 255, 0, 0];
    expect(setAlarmReplyEchoEpoch(inner), epoch);
    inner[5] = 2;
    expect(setAlarmReplyEchoEpoch(inner), isNull);
  });
}
