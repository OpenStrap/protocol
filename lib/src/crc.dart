// CRC primitives — WHOOP 4.0 protocol.
// CRC8 (poly 0x07) over the 2 length bytes; CRC32 (zlib/IEEE) over padded inner.
//
// PURE Dart — no Flutter, no I/O. Do not add dependencies here.

import 'dart:typed_data';

const List<int> _crc8Table = [
  0, 7, 14, 9, 28, 27, 18, 21, 56, 63, 54, 49, 36, 35, 42, 45, //
  112, 119, 126, 121, 108, 107, 98, 101, 72, 79, 70, 65, 84, 83, 90, 93,
  224, 231, 238, 233, 252, 251, 242, 245, 216, 223, 214, 209, 196, 195, 202, 205,
  144, 151, 158, 153, 140, 139, 130, 133, 168, 175, 166, 161, 180, 179, 186, 189,
  199, 192, 201, 206, 219, 220, 213, 210, 255, 248, 241, 246, 227, 228, 237, 234,
  183, 176, 185, 190, 171, 172, 165, 162, 143, 136, 129, 134, 147, 148, 157, 154,
  39, 32, 41, 46, 59, 60, 53, 50, 31, 24, 17, 22, 3, 4, 13, 10,
  87, 80, 89, 94, 75, 76, 69, 66, 111, 104, 97, 102, 115, 116, 125, 122,
  137, 142, 135, 128, 149, 146, 155, 156, 177, 182, 191, 184, 173, 170, 163, 164,
  249, 254, 247, 240, 229, 226, 235, 236, 193, 198, 207, 200, 221, 218, 211, 212,
  105, 110, 103, 96, 117, 114, 123, 124, 81, 86, 95, 88, 77, 74, 67, 68,
  25, 30, 23, 16, 5, 2, 11, 12, 33, 38, 47, 40, 61, 58, 51, 52,
  78, 73, 64, 71, 82, 85, 92, 91, 118, 113, 120, 127, 106, 109, 100, 99,
  62, 57, 48, 55, 34, 37, 44, 43, 6, 1, 8, 15, 26, 29, 20, 19,
  174, 169, 160, 167, 178, 181, 188, 187, 150, 145, 152, 159, 138, 141, 132, 131,
  222, 217, 208, 215, 194, 197, 204, 203, 230, 225, 232, 239, 250, 253, 244, 243,
];

/// Custom CRC-8 (poly 0x07) — applied ONLY to the 2-byte length field.
int crc8(List<int> data) {
  int crc = 0;
  for (final b in data) {
    crc = _crc8Table[(crc ^ b) & 0xFF];
  }
  return crc;
}

// zlib CRC-32 lookup table (IEEE 802.3, reflected, poly 0xEDB88320).
final Uint32List _crc32Table = _makeCrc32Table();

Uint32List _makeCrc32Table() {
  final table = Uint32List(256);
  for (int n = 0; n < 256; n++) {
    int c = n;
    for (int k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    table[n] = c;
  }
  return table;
}

/// Standard zlib CRC-32 over the (padded) inner content. Matches Python zlib.crc32.
int crc32(List<int> data) {
  if (data is Uint8List) return _crc32Sliced(data);
  int crc = 0xFFFFFFFF;
  for (final b in data) {
    crc = _crc32Table[(crc ^ b) & 0xFF] ^ (crc >>> 8);
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

/// CRC-16/MODBUS (init 0xFFFF, reflected poly 0xA001, no final XOR) over the
/// WHOOP 5 (gen5 / "fd4b") 8-byte frame header bytes [0:6]. WHOOP 4 (gen4)
/// frames use [crc8] for header integrity instead; the payload trailer stays
/// [crc32] on BOTH generations. Verified byte-exact against the gen5 client
/// HELLO frame (header `aa 01 08 00 00 01` → 0x71E6).
int crc16Modbus(List<int> data) {
  int crc = 0xFFFF;
  for (final b in data) {
    crc ^= b & 0xFF;
    for (int i = 0; i < 8; i++) {
      if ((crc & 1) != 0) {
        crc = (crc >> 1) ^ 0xA001;
      } else {
        crc >>= 1;
      }
    }
  }
  return crc & 0xFFFF;
}

// Slicing-by-4 tables: _crc32Slice[k * 256 + n] is _crc32Table[n] advanced k
// further zero bytes.
final Uint32List _crc32Slice = () {
  final t = Uint32List(1024);
  for (int n = 0; n < 256; n++) {
    int c = _crc32Table[n];
    t[n] = c;
    for (int k = 1; k < 4; k++) {
      c = _crc32Table[c & 0xFF] ^ (c >>> 8);
      t[k * 256 + n] = c;
    }
  }
  return t;
}();

int _crc32Sliced(Uint8List d) {
  final t = _crc32Slice;
  int crc = 0xFFFFFFFF;
  int i = 0;
  final n4 = d.length & ~3;
  while (i < n4) {
    crc ^= d[i] | (d[i + 1] << 8) | (d[i + 2] << 16) | (d[i + 3] << 24);
    crc = t[768 + (crc & 0xFF)] ^
        t[512 + ((crc >>> 8) & 0xFF)] ^
        t[256 + ((crc >>> 16) & 0xFF)] ^
        t[crc >>> 24];
    i += 4;
  }
  for (; i < d.length; i++) {
    crc = t[(crc ^ d[i]) & 0xFF] ^ (crc >>> 8);
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
