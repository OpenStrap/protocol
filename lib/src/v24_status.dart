// v24_status.dart — the tail of a WHOOP 4 v24 historical record (inner[72:92]).
//
// PURE Dart. Separate from records.dart on purpose: R24.toMap()'s key set is
// frozen (parity oracle + shipped SQLite columns), so nothing here adds a key
// to it. This is an additional, opt-in view of bytes R24 already carries in
// rawTail.
//
// Evidence: 85,331 v24 records + simultaneous R10/R11 live captures from one
// WHOOP 4.0 (one wearer, harvard 41.17.6.0), and the v24 entries already in
// decode_parity_cases.json (recorded by the OpenStrap project: 1,887 entries,
// 629 distinct records). The structural claims that corpus can show are
// asserted in test/v24_status_test.dart.
// Offsets are INNER (packet type 0x2f at inner[0]); add 4 for frame-absolute.

import 'dart:typed_data';

/// Coarse activity state, v24 inner[80] bits 4-5 (duplicated at inner[30]
/// bits 5-6). The names are the firmware's own `SLEEPFLAG` console names.
///
/// This is the strap's coarse flag, not a sleep-stage decode: `sleep` persists
/// while the strap lies off the body.
enum V24ActivityState { wake, still, sleep, up }

/// One of the three 2-byte optical control words at v24 inner[74:80].
///
/// Each word describes one slot of the realtime R11 optical packet, and is
/// enough to rebuild that slot's 25-byte descriptor:
///
///   byte 0 bits 0-3  slot index (0, 1, 2 — constant per word)
///   byte 0 bits 4-5  lane A code   → descriptor lane parameter = code × 800
///   byte 0 bits 6-7  lane B code   → descriptor lane parameter = code × 800
///   byte 1 bits 0-3  drive code    → a per-slot lookup; 12 = configured off
///   byte 1 bits 4-7  flags
///
/// The word for slot 1 describes the R11 packet ONE RECORD LATER (22,419 /
/// 22,419 history/live pairs); same-record pairing mismatches at every
/// setting change. Physical units (LED current, offset DAC, ...) are unknown:
/// the numbers are the descriptor's, nothing more. The drive lookups were
/// built from the same captures, so they are not independent evidence.
class V24SlotControl {
  /// 0, 1 or 2 — R11 slot 1, 2 or 3.
  final int slotIndex;

  /// 0-3. The R11 descriptor's lane-A parameter is [laneAParam].
  final int laneACode;

  /// 0-3. The R11 descriptor's lane-B parameter is [laneBParam].
  final int laneBCode;

  /// 0-15. 12 means configured off; see [configuredOff] and [driveParam].
  final int driveCode;

  /// The word's high nibble of byte 1, unshifted (0x10, 0x20, 0x40, 0x80).
  final int flags;

  const V24SlotControl({
    required this.slotIndex,
    required this.laneACode,
    required this.laneBCode,
    required this.driveCode,
    required this.flags,
  });

  /// Drive code 12: the record says this slot is off. This is configuration,
  /// not a sample count: in 16 records (32 slot observations, at the end of a
  /// window) history said off while R11 still carried 50 samples. For live
  /// data read R11's own sample count.
  bool get configuredOff => driveCode == 12;

  int get laneAParam => laneACode * 800;
  int get laneBParam => laneBCode * 800;

  /// The R11 descriptor's drive parameter for this code, or null when the code
  /// has never been seen next to a live descriptor. NOT interpolated: an
  /// unseen code stays unknown.
  ///
  /// Each slot has its own table; a code seen only in another slot is unknown.
  /// Slot 1 (index 0): 3→600, 5→900, 6→1150, 7→1400, 8→1750, 9→2200,
  /// 10→2750, 11→3350. Slot 2 (index 1): 11→12750. Slot 3 (index 2): 6→4250,
  /// 10→10300.
  int? get driveParam => switch (slotIndex) {
        0 => _kSlot1Drive[driveCode],
        1 => _kSlot2Drive[driveCode],
        2 => _kSlot3Drive[driveCode],
        _ => null,
      };

  /// Slot 1 only: more than 40 of the 50 lane-A samples of the SAME record
  /// sit at the ADC ceiling 524287 (22 positives, 0 exceptions in 22,420
  /// pairs, both directions). It says nothing about lane B.
  bool get laneAClipped => slotIndex == 0 && (flags & 0x10) != 0;

  /// Slot 1 only: as [laneAClipped], for lane B (34 positives, 0 exceptions).
  /// It says nothing about lane A.
  bool get laneBClipped => slotIndex == 0 && (flags & 0x40) != 0;

  static const Map<int, int> _kSlot1Drive = {
    3: 600,
    5: 900,
    6: 1150,
    7: 1400,
    8: 1750,
    9: 2200,
    10: 2750,
    11: 3350,
  };
  static const Map<int, int> _kSlot2Drive = {11: 12750};
  static const Map<int, int> _kSlot3Drive = {6: 4250, 10: 10300};
}

/// Decoded tail of a v24 record. See [parseV24Status].
class V24Status {
  /// u16 LE @ inner[72]. Probably a temperature in tenths of a degree Celsius:
  /// on that scale it reads 34.8-35.4 in every parity-corpus record, plateaus at
  /// 33.3-33.4 on our upper arm, and read 23.0 after 36 min on a table in a room
  /// of roughly 21.5 (the AC setting). It is slow.
  /// The whole range seen is 20.6-43.8; the highest values are from around
  /// charging. There is no reference thermometer, so the scale and accuracy are
  /// not proven. It is not a core body temperature.
  final int temperatureCandidateRaw;

  /// The three optical control words, R11 slots 1, 2, 3 in that order.
  final List<V24SlotControl> slots;

  final V24ActivityState activityState;

  /// u8 @ inner[82]. Non-zero around slot 2/3 measurement windows. Values of
  /// 77-100 look like a percentage (see [percentLikeValue]); the others look
  /// like status codes. This is NOT shown to be SpO2: no reference oximeter
  /// comparison exists.
  final int measurementWindowByte;

  /// u8 @ inner[85]. Looks motion-related. It is 0 in all 237 parity-corpus
  /// records whose state is `still`. Scale unknown.
  final int motionByte;

  /// u8 @ inner[87]. Meaning unknown.
  final int sessionClassByte;

  /// u32 LE @ inner[88]. A cumulative step-like counter. The high half was 0
  /// in every record seen (max 9,045), so a u16 fits equally; the rollover and
  /// any midnight or reboot reset are unknown.
  ///
  /// Against hand-counted steps of one person it reads HIGH: +22 % on a long
  /// walk on the wrist (252 for 207), +21 % on the upper arm (429 for 356),
  /// +5 % to +41 % by gait; and 62 for 30 s of arm shaking with no steps. The
  /// first increment comes 8-20 s after the start of a walk and is 11-13, so
  /// one increment is not one step. Use differences between records; the
  /// absolute value has no known zero.
  final int stepLikeCounter;

  /// u8 @ inner[31], raw 0-255. Grades the record's own R-R slots
  /// (inner[19/21/23/25]): the lower it is, the more likely a beat in the
  /// record is an artefact.
  ///
  /// Measured on the 629 distinct parity-corpus records (425 R-R beats; an
  /// artefact is outside 300-2000 ms or more than 25 % from the median of 9
  /// neighbouring beats): 8.9 % artefacts at 255, 41 % at 200-254, 52 % at
  /// 150-199. The corpus holds no value below 179.
  ///
  /// Unverified: the firmware's formula, any value below 150, and any HRV
  /// benefit. The reporter saw no gain over a simple neighbour-median filter.
  /// Do not read it as a probability or a percentage.
  final int beatConfidence;

  /// u8 @ inner[27], raw. Four bits are tied to other fields on one strap
  /// (firmware 41.17.6.0, 170,111 records):
  ///
  /// - 0x04: set exactly when the HR byte (inner[17]) is 0 (465 records, no
  ///   exception); those records carry no R-R interval. See [hrGateSet].
  /// - 0x01: set exactly when the control byte of slot index 0 (R11 slot 1;
  ///   inner[75], see [V24SlotControl.flags]) has both 0x10 and 0x40 (127
  ///   records).
  /// - 0x08: that slot's drive code changed between the previous two records.
  /// - 0x10: that slot's lane codes (inner[74] bits 4-7) changed between the
  ///   previous two records.
  ///
  /// 0x08 and 0x10 held in all records except 3 of the 46 that end a
  /// recording run by repeating inner[17:32] of the record before it (4
  /// disagreements: one of the 3 has both bits wrong). They need the two previous records, so no getter reads
  /// them. 0x40 and 0x80 are common and 0x02 is rare (2 records); their
  /// meanings are unknown. 0x20 was never set.
  final int qualityFlags27;

  /// u8 @ inner[28], raw. Bit 0 marks R-R stand-ins: see [rrStandInMarked].
  /// In the corpus 47 % of beats in records with it set are artefacts against
  /// 20 % with it clear. 0x08, 0x10, 0x20, 0x40 and 0x80 also occur (0x10
  /// came with 0x20 in 35,172 of 35,177 records on one strap); their meanings
  /// are unknown.
  final int qualityFlags28;

  /// float32 LE @ inner[32], raw, unit and formula unknown. Tracks motion:
  /// across the corpus it is finite in every record, median 0.008 and never
  /// above 0.03 while [activityState] is `still` (79 records), median 0.041
  /// with 68 % above 0.03 while `wake` (550 records). The corpus has no
  /// `sleep` or `up` records.
  ///
  /// Unverified: the correlation with the live accelerometer, the match with
  /// the firmware sleep detector's counts, the units. Do not feed it into
  /// sleep staging. Null when the four bytes are not a finite float.
  final double? motionIntensityRaw;

  const V24Status({
    required this.temperatureCandidateRaw,
    required this.slots,
    required this.activityState,
    required this.measurementWindowByte,
    required this.motionByte,
    required this.sessionClassByte,
    required this.stepLikeCounter,
    required this.beatConfidence,
    required this.qualityFlags27,
    required this.qualityFlags28,
    required this.motionIntensityRaw,
  });

  /// Bit 0x04 of [qualityFlags27]: on one strap it is set exactly when HR is
  /// 0 (465 of 170,111 records), and those records hold no R-R interval. It
  /// reads as "no HR yet", not as a measured heart rate of 0.
  bool get hrGateSet => qualityFlags27 & 0x04 != 0;

  /// Bit 0 of [qualityFlags28]. On one strap (firmware 41.17.6.0, 148,424
  /// R-R intervals) every interval lay in [lower, 2400] ms, with lower 333 or
  /// 500 depending on state and motion, and the boundary values came with
  /// this bit: 333 ms 269/269, 500 ms 11,915/11,918, 2400 ms 572/572. 499
  /// and 501 occurred 2 and 32 times. The marked 500 ms values are stand-ins,
  /// not beats: about 11,000 of 112,000 intervals in `sleep`, in records whose
  /// HR had median 64 bpm and was <= 90 in 99.9 % (500 ms is 120 bpm).
  ///
  /// When it is set, treat an interval of exactly 333, 500 or 2400 ms in the
  /// same record as a stand-in and leave it out of HRV. Other intervals in
  /// the record are unaffected. See [isRrStandIn].
  bool get rrStandInMarked => qualityFlags28 & 0x01 != 0;

  /// Whether [rrMs], an interval from this record, is a stand-in: the record
  /// is [rrStandInMarked] and the interval is exactly 333, 500 or 2400 ms.
  bool isRrStandIn(int rrMs) =>
      rrStandInMarked && (rrMs == 333 || rrMs == 500 || rrMs == 2400);

  /// Slots 2 and 3 are both configured on. Configuration only: see
  /// [V24SlotControl.configuredOff].
  ///
  /// false when either slot carries the off code 12; true only when both carry
  /// a drive code seen next to a live descriptor ([V24SlotControl.driveParam]);
  /// null otherwise (an unseen code, or fewer than three slots), since the
  /// on/off meaning of those codes is not established.
  bool? get slotsConfiguredOn {
    if (slots.length < 3) return null;
    final s2 = slots[1], s3 = slots[2];
    if (s2.configuredOff || s3.configuredOff) return false;
    if (s2.driveParam != null && s3.driveParam != null) return true;
    return null;
  }

  /// [measurementWindowByte] when it is 77-100 AND slots 2/3 carry one of the
  /// drive-code pairs in [_kPercentLikePairs] (11/6 to 11/11), else null.
  /// On one strap (170,111 records, 103 measurement windows) a value in that
  /// range occurred only with those pairs: 11/6 482 records, 11/7 149,
  /// 11/8 448, 11/9 156, 11/10 17, 11/11 80. Every other pair, seen or
  /// unseen, gives null. Null too when there are fewer than three slots.
  ///
  /// The pair only gates the value: drive codes 7, 8, 9 and 11 have no known
  /// descriptor value, so [slotsConfiguredOn] stays null for them.
  int? get percentLikeValue => slots.length >= 3 &&
          (_kPercentLikePairs[slots[1].driveCode]
                  ?.contains(slots[2].driveCode) ??
              false) &&
          measurementWindowByte >= 77 &&
          measurementWindowByte <= 100
      ? measurementWindowByte
      : null;

  /// Slot-2 drive code -> slot-3 drive codes seen with percent-like values.
  /// An explicit allowlist: a pair not listed stays closed.
  static const Map<int, Set<int>> _kPercentLikePairs = {
    11: {6, 7, 8, 9, 10, 11},
  };

  /// What [measurementWindowByte] holds. See [V24WindowByteClass].
  V24WindowByteClass get measurementWindowByteClass {
    final v = measurementWindowByte;
    if (v == 0) return V24WindowByteClass.none;
    if (percentLikeValue != null) return V24WindowByteClass.percentLike;
    if (_kStatusBytes.contains(v) &&
        slots.length >= 3 &&
        (_kPercentLikePairs[slots[1].driveCode]?.contains(slots[2].driveCode) ??
            false)) {
      return V24WindowByteClass.status;
    }
    return V24WindowByteClass.unknown;
  }

  /// The 23 status bytes seen on one strap (1,726 records). All have bit 0x40
  /// clear. An explicit list: an unseen combination of bits, or any value
  /// outside 0-255, stays [V24WindowByteClass.unknown].
  static const Set<int> _kStatusBytes = {
    0x01, 0x02, 0x03, 0x04, 0x08, 0x10, 0x14, 0x18, 0x20, 0x24, 0x28, 0x30, //
    0x34, 0x38, 0x80, 0x84, 0x88, 0x90, 0x94, 0x98, 0xa0, 0xa4, 0xa8,
  };

  /// [measurementWindowByte] when it is a status byte
  /// ([V24WindowByteClass.status]), else null. Read it as a bit set; the bits
  /// overlap. Their meanings are not established.
  int? get statusBits => measurementWindowByteClass == V24WindowByteClass.status
      ? measurementWindowByte
      : null;
}

/// The three kinds of non-zero [V24Status.measurementWindowByte].
///
/// On one strap (170,111 records) the byte was 0 outside measurement windows
/// (slots 2/3 on the idle code 12) in every record. Inside windows (3,059
/// records, all under the pairs 11/6 to 11/11) it was a value in 77-100 in
/// 1,332 records and a byte with bit 0x40 clear in 1,726. 77-100 all have
/// 0x40 set, so the two never overlap. One record held 72 (0x48), which fits
/// neither. Bits seen in status bytes: 0x01 6, 0x02 11, 0x04 72, 0x08 227,
/// 0x10 451, 0x20 1,002, 0x80 910; 0x10 sits mostly at window positions 1-4.
/// Parsing bits inside a percent-like value would invent flags: keep the
/// classes apart.
enum V24WindowByteClass {
  /// The byte is 0.
  none,

  /// A value in 77-100 under a listed drive pair: [V24Status.percentLikeValue].
  percentLike,

  /// One of the 23 status bytes seen, under a listed drive pair:
  /// [V24Status.statusBits]. All have bit 0x40 clear.
  status,

  /// Anything else that is non-zero: 0x48, a byte with 0x40 clear that is
  /// not in the seen list, any value outside 0-255, or any non-zero byte under
  /// an unlisted pair.
  unknown,
}

/// Decode inner[72:92] (and the raw beat-quality / motion fields at inner[27:29],
/// [31] and [32:36]) of a WHOOP 4 **v24** historical record.
///
/// Returns null for anything that is not a 96-byte v24 record, and for a
/// record whose three control words do not carry the slot indices 0, 1, 2 —
/// that structure held in every real record seen, so a record without it is
/// not this layout and reading its fields would be fabrication. All 85,331 of our
/// records and every corpus record are exactly 96 bytes.
V24Status? parseV24Status(Uint8List inner) {
  if (inner.length != 96 || inner[0] != 0x2f || inner[1] != 24) return null;
  final slots = <V24SlotControl>[];
  for (var i = 0; i < 3; i++) {
    final b0 = inner[74 + 2 * i];
    final b1 = inner[75 + 2 * i];
    if ((b0 & 0x0f) != i) return null;
    slots.add(V24SlotControl(
      slotIndex: i,
      laneACode: (b0 >> 4) & 3,
      laneBCode: (b0 >> 6) & 3,
      driveCode: b1 & 0x0f,
      flags: b1 & 0xf0,
    ));
  }
  final view =
      inner.buffer.asByteData(inner.offsetInBytes, inner.lengthInBytes);
  final motion = view.getFloat32(32, Endian.little);
  return V24Status(
    temperatureCandidateRaw: view.getUint16(72, Endian.little),
    slots: List.unmodifiable(slots),
    activityState: V24ActivityState.values[(inner[80] >> 4) & 3],
    measurementWindowByte: inner[82],
    motionByte: inner[85],
    sessionClassByte: inner[87],
    stepLikeCounter: view.getUint32(88, Endian.little),
    beatConfidence: inner[31],
    qualityFlags27: inner[27],
    qualityFlags28: inner[28],
    motionIntensityRaw: motion.isFinite ? motion : null,
  );
}

/// Rebuild the 25-byte R11 slot-1 descriptor (R11 inner[13:38]) that the
/// NEXT record's realtime packet carries, from a v24 record's first control
/// word. Null when the drive code has no known descriptor value. Throws
/// [ArgumentError] for a hand-built control whose lane codes are outside 0-3,
/// which no real control word can carry.
///
///   00 32 04 <drive> 05 <drive> 01 <drive> 04 20 00 00 00 <laneA>
///   05 20 00 00 00 <laneB>            (u16 little-endian)
Uint8List? v24NextSlot1Descriptor(V24SlotControl slot1) {
  if (slot1.laneACode < 0 || slot1.laneACode > 3) {
    throw ArgumentError.value(slot1.laneACode, 'laneACode', 'must be 0..3');
  }
  if (slot1.laneBCode < 0 || slot1.laneBCode > 3) {
    throw ArgumentError.value(slot1.laneBCode, 'laneBCode', 'must be 0..3');
  }
  final d = slot1.slotIndex == 0 ? slot1.driveParam : null;
  if (d == null) return null;
  final a = slot1.laneAParam, b = slot1.laneBParam;
  return Uint8List.fromList([
    0x00, 0x32, 0x04, d & 0xff, d >> 8, 0x05, d & 0xff, d >> 8, 0x01, //
    d & 0xff, d >> 8, 0x04, 0x20, 0x00, 0x00, 0x00, a & 0xff, a >> 8, //
    0x05, 0x20, 0x00, 0x00, 0x00, b & 0xff, b >> 8,
  ]);
}
