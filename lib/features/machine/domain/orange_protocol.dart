import 'dart:typed_data';

/// Orange-juice machine protocol V1.2 (D20260418).
///
/// RS232, 115200 baud, 8 data bits, no parity, 1 stop bit.
/// Frame: 0x4A, device 0x01, command, length, data, CRC16/MODBUS low, high, 0x54.
/// CRC covers the device byte through the data bytes.
class OrangeFrame {
  OrangeFrame(this.command, this.data);

  static const int header = 0x4A;
  static const int tail = 0x54;
  static const int device = 0x01;

  final int command;
  final List<int> data;

  Uint8List encode() {
    final payload = <int>[
      device,
      command & 0xFF,
      data.length & 0xFF,
      ...data.map((byte) => byte & 0xFF),
    ];
    final crc = crc16Modbus(payload);
    return Uint8List.fromList(<int>[
      header,
      ...payload,
      crc & 0xFF,
      (crc >> 8) & 0xFF,
      tail,
    ]);
  }

  String get hex =>
      encode().map((byte) => byte.toRadixString(16).padLeft(2, '0')).join(' ');
}

int crc16Modbus(List<int> bytes) {
  var crc = 0xFFFF;
  for (final byte in bytes) {
    crc ^= byte & 0xFF;
    for (var bit = 0; bit < 8; bit++) {
      if ((crc & 0x0001) != 0) {
        crc = (crc >> 1) ^ 0xA001;
      } else {
        crc >>= 1;
      }
    }
  }
  return crc & 0xFFFF;
}

class FrameParser {
  final List<int> _buffer = <int>[];

  void clear() => _buffer.clear();

  List<OrangeFrame> add(List<int> bytes) {
    _buffer.addAll(bytes);
    final frames = <OrangeFrame>[];
    while (_buffer.length >= 7) {
      final start = _buffer.indexOf(OrangeFrame.header);
      if (start < 0) {
        _buffer.clear();
        break;
      }
      if (start > 0) {
        _buffer.removeRange(0, start);
      }
      if (_buffer.length < 4) {
        break;
      }
      final length = _buffer[3];
      final total = 7 + length;
      if (length > 64) {
        _buffer.removeAt(0);
        continue;
      }
      if (_buffer.length < total) {
        break;
      }
      final candidate = _buffer.sublist(0, total);
      if (candidate.last != OrangeFrame.tail || candidate[1] != OrangeFrame.device) {
        _buffer.removeAt(0);
        continue;
      }
      final covered = candidate.sublist(1, 4 + length);
      final crc = crc16Modbus(covered);
      final actual = candidate[4 + length] | (candidate[5 + length] << 8);
      if (crc != actual) {
        _buffer.removeAt(0);
        continue;
      }
      frames.add(OrangeFrame(candidate[2], candidate.sublist(4, 4 + length)));
      _buffer.removeRange(0, total);
    }
    return frames;
  }
}

class OrangeCommands {
  static Uint8List order(int cups) => OrangeFrame(0x01, <int>[cups & 0xFF]).encode();

  static Uint8List queryStatus() => OrangeFrame(0x06, const <int>[]).encode();

  static Uint8List queryOrder() => OrangeFrame(0x05, const <int>[]).encode();

  static Uint8List queryTemperature() => OrangeFrame(0x0A, const <int>[]).encode();

  static Uint8List queryPosition() => OrangeFrame(0x0B, const <int>[]).encode();

  static Uint8List queryOrangesPerCup() => OrangeFrame(0x0C, const <int>[]).encode();

  static Uint8List queryWarnings() => OrangeFrame(0x1E, const <int>[]).encode();

  static Uint8List cancelOrder() => OrangeFrame(0x07, const <int>[0x01]).encode();

  static Uint8List stopNow() => OrangeFrame(0x07, const <int>[0x02]).encode();

  static Uint8List startOta() => OrangeFrame(0x80, const <int>[]).encode();

  /// Parameter 0x03. Values are uint32, little-endian. Units are in the factory manual.
  static Uint8List setParameter(int parameter, int first, int second, int third) {
    return OrangeFrame(0x03, <int>[
      parameter & 0xFF,
      ..._u32(first),
      ..._u32(second),
      ..._u32(third),
    ]).encode();
  }

  static Uint8List debug(int action, bool enable) {
    return OrangeFrame(0x04, <int>[action & 0xFF, enable ? 1 : 0]).encode();
  }

  static List<int> _u32(int value) {
    final bits = value & 0xFFFFFFFF;
    return <int>[bits & 0xFF, (bits >> 8) & 0xFF, (bits >> 16) & 0xFF, (bits >> 24) & 0xFF];
  }
}

const Map<int, String> machineErrors = <int, String>{
  0xFF: 'خطأ CRC',
  0x00: 'مفيش عطل',
  0x01: 'عطل إنزال الكوب',
  0x02: 'عطل الاستلام',
  0x03: 'عطل باب الاستلام',
  0x04: 'عطل موتور',
  0x05: 'عطل مستوى البرتقال',
  0x06: 'عطل عد البرتقال',
  0x07: 'عطل إنزال الغطاء',
  0x08: 'عطل الهوبر للمسار الطويل',
  0x09: 'عطل المسار الطويل للقصير',
  0x0A: 'عطل القرص الدوار',
  0x0C: 'مستني تهيئة',
  0x0D: 'موتور العصارة مشتغلش',
};

const Map<int, String> orderStates = <int, String>{
  0x01: 'الطلب اتقبل',
  0x02: 'عطل في الطلب',
  0x03: 'بيتحضر',
  0x04: 'الكوب خلص',
  0x05: 'الطلب اكتمل',
};

const Map<int, String> positions = <int, String>{
  0: 'الوضع الأصلي',
  1: 'القمع نازل / بدء العصير',
  2: 'القمع طالع / نهاية العصير',
  3: 'إنزال الكوب',
  4: 'إنزال الغطاء',
  5: 'ضغط الغطاء',
  6: 'موضع الاستلام',
};

const Map<int, String> debugActions = <int, String>{
  0x01: 'القرص الدوار',
  0x02: 'إنزال كوب',
  0x03: 'إنزال غطاء',
  0x04: 'المسار الطويل',
  0x05: 'المسار القصير',
  0x06: 'موتور العصارة',
  0x07: 'الهوبر',
  0x08: 'باب الاستلام',
  0x09: 'تهيئة',
  0x0A: 'قراءة الحساسات',
  0x0B: 'القفل الإلكتروني',
  0x0C: 'تنظيف يدوي',
  0x0D: 'موتور مستوى العصير',
  0x0E: 'موتور ضغط الغطاء',
  0x0F: 'موتور فلتر اللب',
  0x10: 'تنظيف تلقائي',
};

String describeFrame(OrangeFrame frame) {
  final data = frame.data;
  switch (frame.command) {
    case 0x01:
      if (data.isEmpty) {
        return 'طلب';
      }
      final state = orderStates[data[0]] ?? 'طلب ${data[0]}';
      final cups = data.length > 1 ? '، أكواب ${data[1]}' : '';
      return '$state$cups';
    case 0x02:
      if (data.isEmpty) {
        return 'حالة أعطال';
      }
      return machineErrors[data[0]] ?? 'عطل ${data[0]}';
    case 0x03:
      if (data.isEmpty) {
        return 'إعداد';
      }
      return data[0] == 1 ? 'الإعداد اتحفظ' : 'الإعداد اترفض';
    case 0x04:
      if (data.isEmpty) {
        return 'تجريب';
      }
      return data[0] == 1 ? 'أمر التجريب اتقبل' : 'أمر التجريب اترفض';
    case 0x05:
      if (data.isEmpty) {
        return 'حالة الطلب';
      }
      final state = orderStates[data[0]] ?? 'حالة ${data[0]}';
      final cups = data.length > 1 ? '، أكواب ${data[1]}' : '';
      return '$state$cups';
    case 0x06:
      return 'استعلام حالة';
    case 0x07:
      if (data.isEmpty) {
        return 'أمر مضيف';
      }
      return data[0] == 1 ? 'الأمر اتقبل' : 'الأمر اترفض';
    case 0x08:
      final count = data.isEmpty ? 0 : data[0];
      return 'برتقال الطلب: $count';
    case 0x09:
      const locks = <int, String>{0: 'القفل مقفول', 1: 'القفل مفتوح', 2: 'القفل متعطل'};
      return data.isEmpty ? 'القفل' : (locks[data[0]] ?? 'قفل ${data[0]}');
    case 0x0A:
      if (data.length < 2) {
        return 'الحرارة';
      }
      const signs = <int, String>{0: 'عطل حساس الحرارة', 1: '', 2: '-', 3: 'حساس الحرارة متعطل'};
      final sign = signs[data[0]] ?? '';
      if (data[0] == 0 || data[0] == 3) {
        return sign;
      }
      return 'الحرارة $sign${data[1]} م';
    case 0x0B:
      if (data.isEmpty) {
        return 'الموضع';
      }
      return positions[data[0]] ?? 'موضع ${data[0]}';
    case 0x0C:
      return 'برتقال الكوب: ${data.isEmpty ? 0 : data[0]}';
    case 0x0E:
      return _warningText(data);
    case 0x1E:
      return _warningQuery(data);
    default:
      return 'أمر 0x${frame.command.toRadixString(16)}';
  }
}

String _warningText(List<int> data) {
  if (data.length < 2) {
    return 'Warning';
  }
  final stock = data[1] == 1 ? 'in stock' : 'empty';
  switch (data[0]) {
    case 0x00:
      return 'Cups $stock';
    case 0x01:
      return 'Lids $stock';
    case 0x03:
      return data[1] == 0 ? 'Lid drop ok' : 'Lid drop failed';
    default:
      return 'Warning ${data[0]}=${data[1]}';
  }
}

String _warningQuery(List<int> data) {
  if (data.length < 6) {
    return 'Warnings';
  }
  final cups = data[1] == 1 ? 'cups in stock' : 'cups empty';
  final lids = data[3] == 1 ? 'lids in stock' : 'lids empty';
  final lidDrop = data[5] == 0 ? 'lid drop ok' : 'lid drop failed';
  return '$cups, $lids, $lidDrop';
}
