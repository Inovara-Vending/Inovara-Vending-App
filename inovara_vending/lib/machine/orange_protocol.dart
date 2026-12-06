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
  0xFF: 'CRC check failed',
  0x00: 'No error',
  0x01: 'Cup drop fault',
  0x02: 'Pickup fault',
  0x03: 'Pickup door fault',
  0x04: 'Motor fault',
  0x05: 'Orange level fault',
  0x06: 'Orange count fault',
  0x07: 'Lid drop fault',
  0x08: 'Hopper to long-slot fault',
  0x09: 'Long slot to short-slot fault',
  0x0A: 'Turntable fault',
  0x0C: 'Waiting for initialization',
  0x0D: 'Juicer motor did not run',
};

const Map<int, String> orderStates = <int, String>{
  0x01: 'Order accepted',
  0x02: 'Order fault',
  0x03: 'Making',
  0x04: 'Cup finished',
  0x05: 'Order complete',
};

const Map<int, String> positions = <int, String>{
  0: 'Home',
  1: 'Funnel down, juice start',
  2: 'Funnel up, juice end',
  3: 'Cup drop',
  4: 'Lid drop',
  5: 'Lid press',
  6: 'Pickup position',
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
        return 'Order';
      }
      final state = orderStates[data[0]] ?? 'Order data ${data[0]}';
      final cups = data.length > 1 ? ', cups made ${data[1]}' : '';
      return '$state$cups';
    case 0x02:
      if (data.isEmpty) {
        return 'Error';
      }
      return machineErrors[data[0]] ?? 'Error ${data[0]}';
    case 0x03:
      if (data.isEmpty) {
        return 'Parameter';
      }
      return data[0] == 1 ? 'Parameter saved' : 'Parameter rejected';
    case 0x04:
      if (data.isEmpty) {
        return 'Debug';
      }
      return data[0] == 1 ? 'Debug accepted' : 'Debug rejected';
    case 0x05:
      if (data.isEmpty) {
        return 'Order status';
      }
      final state = orderStates[data[0]] ?? 'Status ${data[0]}';
      final cups = data.length > 1 ? ', cups made ${data[1]}' : '';
      return '$state$cups';
    case 0x06:
      return 'Status query';
    case 0x07:
      if (data.isEmpty) {
        return 'Host command';
      }
      return data[0] == 1 ? 'Command accepted' : 'Command rejected';
    case 0x08:
      final count = data.isEmpty ? 0 : data[0];
      return 'Oranges used this order: $count';
    case 0x09:
      const locks = <int, String>{0: 'Lock closed', 1: 'Lock open', 2: 'Lock disabled'};
      return data.isEmpty ? 'Lock' : (locks[data[0]] ?? 'Lock ${data[0]}');
    case 0x0A:
      if (data.length < 2) {
        return 'Temperature';
      }
      const signs = <int, String>{0: 'NTC fault', 1: '', 2: '-', 3: 'NTC disabled'};
      final sign = signs[data[0]] ?? '';
      if (data[0] == 0 || data[0] == 3) {
        return sign;
      }
      return 'Temperature $sign${data[1]} C';
    case 0x0B:
      if (data.isEmpty) {
        return 'Position';
      }
      return positions[data[0]] ?? 'Position ${data[0]}';
    case 0x0C:
      return 'Oranges this cup: ${data.isEmpty ? 0 : data[0]}';
    case 0x0E:
      return _warningText(data);
    case 0x1E:
      return _warningQuery(data);
    default:
      return 'Command 0x${frame.command.toRadixString(16)}';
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
