import 'dart:async';

import 'package:flutter/services.dart';

enum CashProtocol { auto, modbus, mdb232, ict }

/// Arms and drives a bill acceptor so it actually pulls notes.
///
/// Factory juice boards leave the validator **inhibited** until the VMC sends
/// an enable command. This class:
/// 1. Opens the cash UART (never the juice port)
/// 2. Sends MDB232 and/or ICT enable / reset / poll
/// 3. Auto-accepts escrow bills and adds denominations to [insertedEgp]
/// 4. Re-arms every few seconds (validators drop enable if not polled)
/// 5. Disables on [close] so idle machines reject cash
class CashReader {
  CashReader({
    MethodChannel? methods,
    this.noteEgp = 50,
    this.protocol = CashProtocol.modbus,
    this.denominations = const <int>[5, 10, 20, 50, 100, 200],
    this.juicePort = '/dev/ttyS3',
  }) : _methods = methods ?? const MethodChannel('com.inovara.vending/cash');

  final MethodChannel _methods;
  final int noteEgp;
  final CashProtocol protocol;
  final List<int> denominations;
  final String juicePort;

  final StreamController<int> _credits = StreamController<int>.broadcast();
  final StreamController<String> _status = StreamController<String>.broadcast();
  final List<int> _rx = <int>[];

  Timer? _poll;
  Timer? _keepAlive;
  bool opened = false;
  bool armed = false;
  bool deviceSeen = false;
  String? port;
  String lastStatus = '';
  String? lastWriteError;
  int insertedEgp = 0;
  int targetEgp = 0;
  int commandsSent = 0;
  CashProtocol activeProtocol = CashProtocol.modbus;
  bool _mdbAnswer = false;

  // MODBUS-RTU state (this fleet's Waferstar MDB232 adapter is a MODBUS slave
  // at address 0x01 — confirmed by the frame 01 03 04 00 00 00 00 FA33).
  List<int> _mbRegs = const <int>[];
  List<int> _mbPrevRegs = const <int>[];
  final List<String> _captureFrames = <String>[];

  /// Last decoded MODBUS holding registers (for diagnostics).
  List<int> get modbusRegisters => List<int>.unmodifiable(_mbRegs);

  /// Recent raw frames seen on the cash port (hex, newest last).
  List<String> get captureFrames => List<String>.unmodifiable(_captureFrames);

  Stream<int> get credits => _credits.stream;
  Stream<String> get status => _status.stream;

  Future<bool> open(
    String preferredPath, {
    int baud = 9600,
    List<String> fallbacks = const <String>['/dev/ttyS4', '/dev/ttyS1', '/dev/ttyUSB0', '/dev/ttyS2'],
  }) async {
    await close();
    final candidates = <String>{
      preferredPath,
      ...fallbacks,
    }.where((path) => path.isNotEmpty && path != juicePort).toList();

    String? silentPath;
    for (final path in candidates) {
      for (final attempt in _lineAttempts()) {
        if (!await _tryOpen(path, baud: baud, parity: attempt.parity)) {
          continue;
        }
        activeProtocol = attempt.proto;
        if (await _probe(attempt.proto)) {
          _emitStatus('cash_protocol:${attempt.proto.name}');
          return true;
        }
        silentPath ??= path;
        await _releasePort();
      }
    }
    // This fleet uses an MDB232 adapter (9600 8N1). A silent port still gets
    // the MDB enable command. ICT 8E1 is only used when the config says ict.
    if (silentPath != null) {
      final ict = protocol == CashProtocol.ict;
      if (await _tryOpen(silentPath, baud: baud, parity: ict ? 'even' : 'none')) {
        activeProtocol = protocol == CashProtocol.ict
            ? CashProtocol.ict
            : (protocol == CashProtocol.mdb232
                ? CashProtocol.mdb232
                : CashProtocol.modbus);
        _emitStatus('cash_protocol:${activeProtocol.name}');
        return true;
      }
    }
    _emitStatus('cash_offline');
    return false;
  }

  List<({String parity, CashProtocol proto})> _lineAttempts() {
    if (protocol == CashProtocol.ict) {
      return <({String parity, CashProtocol proto})>[
        (parity: 'even', proto: CashProtocol.ict),
      ];
    }
    if (protocol == CashProtocol.mdb232) {
      return <({String parity, CashProtocol proto})>[
        (parity: 'none', proto: CashProtocol.mdb232),
      ];
    }
    // Default: MODBUS-RTU (8N1, slave 0x01).
    return <({String parity, CashProtocol proto})>[
      (parity: 'none', proto: CashProtocol.modbus),
    ];
  }

  Future<bool> _probe(CashProtocol proto) async {
    deviceSeen = false;
    _mdbAnswer = false;
    _rx.clear();
    await _clearRx();
    if (proto == CashProtocol.ict) {
      await _write(const <int>[0x02]);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      await _write(const <int>[0x3E]);
    } else if (proto == CashProtocol.modbus) {
      await _modbusRead();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await _drainAndParse();
      // Some adapters auto-push frames without a request; listen a bit more.
      if (!_mdbAnswer) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        await _drainAndParse();
      }
      return _mdbAnswer;
    } else {
      await _mdbEnable();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      await _write(const <int>[0x33]);
    }
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await _drainAndParse();
    return proto == CashProtocol.ict ? deviceSeen : _mdbAnswer;
  }

  Future<void> _releasePort() async {
    opened = false;
    armed = false;
    port = null;
    try {
      await _methods.invokeMethod<void>('close');
    } on MissingPluginException {
      // Ignored.
    } on PlatformException {
      // Ignored.
    }
  }

  Future<bool> _tryOpen(String path, {required int baud, required String parity}) async {
    try {
      final error = await _methods.invokeMethod<String>('open', <String, Object>{
        'path': path,
        'baud': baud,
        'parity': parity,
      });
      if (error != null && error.isNotEmpty) {
        return false;
      }
      opened = true;
      port = path;
      insertedEgp = 0;
      _rx.clear();
      _emitStatus('cash_port:$path');
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Tell the validator we are ready to take cash for [amountEgp].
  Future<bool> arm({required int amountEgp}) async {
    if (!opened) {
      return false;
    }
    targetEgp = amountEgp;
    insertedEgp = 0;
    await _clearRx();
    final sentBefore = commandsSent;
    if (activeProtocol == CashProtocol.ict) {
      await _ictEnable();
    } else if (activeProtocol == CashProtocol.modbus) {
      await _modbusEnable();
    } else {
      await _mdbInitAndEnable();
    }
    if (commandsSent <= sentBefore) {
      _emitStatus('cash_write_failed:${lastWriteError ?? 'no-write'}');
      return false;
    }

    armed = true;
    _poll?.cancel();
    _keepAlive?.cancel();
    _poll = Timer.periodic(const Duration(milliseconds: 200), (_) => _tick());
    _keepAlive = Timer.periodic(const Duration(seconds: 1), (_) => _rearm());
    _emitStatus('cash_armed');
    return true;
  }

  Future<void> _mdbEnable() async {
    // The MDB232/Waferstar family ships two firmware dialects on RS232:
    //  * MDB-compatible: BILL TYPE 0x34 + 4 bytes (FF FF FF FF = all bills + escrow)
    //  * Simplified:     Enable BA 0x04 + 4 bytes
    // We send both so whichever firmware is inside un-inhibits and pulls notes.
    await _write(const <int>[0x34, 0xFF, 0xFF, 0xFF, 0xFF]);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await _write(const <int>[0x04, 0xFF, 0xFF, 0xFF, 0xFF]);
  }

  Future<void> _mdbPoll() async {
    // 0x33 = MDB POLL, 0x01 = simplified Get-Status. The simplified adapter
    // inhibits acceptance if it is not polled within ~3s, so poll both.
    await _write(const <int>[0x33]);
    await _write(const <int>[0x01]);
  }

  Future<void> _mdbInitAndEnable() async {
    // RESET both dialects.
    await _write(const <int>[0x30]);
    await _write(const <int>[0x02]);
    await Future<void>.delayed(const Duration(milliseconds: 180));
    // SETUP / read config both dialects.
    await _write(const <int>[0x31]);
    await _write(const <int>[0x03]);
    await Future<void>.delayed(const Duration(milliseconds: 180));
    await _mdbEnable();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    await _mdbEnable();
    await _mdbPoll();
  }

  // --- MODBUS-RTU (Waferstar MDB232 adapter, slave 0x01) ---------------------

  static int _crc16(List<int> data) {
    var crc = 0xFFFF;
    for (final byte in data) {
      crc ^= byte & 0xFF;
      for (var i = 0; i < 8; i++) {
        if ((crc & 1) != 0) {
          crc = (crc >> 1) ^ 0xA001;
        } else {
          crc >>= 1;
        }
      }
    }
    return crc & 0xFFFF;
  }

  /// addr 0x01 + function + body + CRC16 (little-endian).
  static List<int> _mbFrame(int func, List<int> body) {
    final frame = <int>[0x01, func, ...body];
    final crc = _crc16(frame);
    frame.add(crc & 0xFF);
    frame.add((crc >> 8) & 0xFF);
    return frame;
  }

  /// Read 8 holding registers from address 0 (func 0x03).
  Future<void> _modbusRead() async {
    await _write(_mbFrame(0x03, const <int>[0x00, 0x00, 0x00, 0x08]));
  }

  /// Best-effort enable of bill acceptance. The exact register is confirmed by
  /// the live capture; we try the common slots so the roller un-inhibits.
  Future<void> _modbusEnable() async {
    // Write single register (func 0x06): reg0 / reg1 = 1 (enable).
    await _write(_mbFrame(0x06, const <int>[0x00, 0x00, 0x00, 0x01]));
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await _write(_mbFrame(0x06, const <int>[0x00, 0x01, 0x00, 0x01]));
    await Future<void>.delayed(const Duration(milliseconds: 40));
    // Write single coil (func 0x05): coil0 ON.
    await _write(_mbFrame(0x05, const <int>[0x00, 0x00, 0xFF, 0x00]));
    await Future<void>.delayed(const Duration(milliseconds: 40));
    // Prime a read so we immediately see the register state.
    await _modbusRead();
  }

  Future<void> _modbusDisable() async {
    await _write(_mbFrame(0x06, const <int>[0x00, 0x00, 0x00, 0x00]));
    await _write(_mbFrame(0x05, const <int>[0x00, 0x00, 0x00, 0x00]));
  }

  Future<void> _ictEnable() async {
    // 0x02 clears power-up. 0x3E is the command that lets the motor pull notes.
    await _write(const <int>[0x02]);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await _write(const <int>[0x3E]);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await _write(const <int>[0x3E]);
  }

  Future<void> _mdbDisable() async {
    await _write(const <int>[0x34, 0x00, 0x00, 0x00, 0x00]);
  }

  Future<void> _ictDisable() async {
    await _write(const <int>[0x5E]);
  }

  Future<void> _rearm() async {
    if (!opened || !armed) {
      return;
    }
    if (activeProtocol == CashProtocol.ict) {
      await _write(const <int>[0x3E]);
    } else if (activeProtocol == CashProtocol.modbus) {
      await _modbusEnable();
    } else {
      await _mdbEnable();
      await _mdbPoll();
    }
  }

  Future<void> _tick() async {
    if (!opened || !armed) {
      return;
    }
    if (activeProtocol == CashProtocol.modbus) {
      // Poll the holding registers; the slave answers with the credit frame.
      await _modbusRead();
    } else if (activeProtocol != CashProtocol.ict) {
      // Continuous poll keeps the adapter alive. ICT must not see these bytes.
      await _mdbPoll();
    }
    await _drainAndParse();
  }

  Future<void> _drainAndParse() async {
    try {
      final result = await _methods.invokeMethod<dynamic>('drain');
      if (result == null) {
        return;
      }
      final bytes = result is Uint8List
          ? result
          : Uint8List.fromList((result as List).cast<int>());
      if (bytes.isEmpty) {
        return;
      }
      deviceSeen = true;
      if (_looksLikeMdb(bytes)) {
        _mdbAnswer = true;
      }
      _rx.addAll(bytes);
      if (_rx.length > 512) {
        _rx.removeRange(0, _rx.length - 256);
      }
      _parseBuffer();
    } on MissingPluginException {
      // Ignored.
    } on PlatformException {
      // Ignored.
    }
  }

  void _parseBuffer() {
    if (activeProtocol == CashProtocol.modbus) {
      _parseModbus();
      return;
    }
    var i = 0;
    while (i < _rx.length) {
      final b = _rx[i] & 0xFF;

      if (activeProtocol == CashProtocol.ict && (b == 0x80 || b == 0x8F)) {
        activeProtocol = CashProtocol.ict;
        unawaited(_ictEnable());
        i += 1;
        continue;
      }

      // ICT: bill validated then type byte.
      if (activeProtocol == CashProtocol.ict && b == 0x81 && i + 1 < _rx.length) {
        final type = _rx[i + 1] & 0xFF;
        if (type >= 0x40 && type <= 0x44) {
          activeProtocol = CashProtocol.ict;
          final egp = _denomForIndex(type - 0x40);
          unawaited(_handleEscrowCredit(egp, ict: true));
          i += 2;
          continue;
        }
      }

      // ICT enable/inhibit echo.
      if (activeProtocol == CashProtocol.ict && b == 0x3E) {
        armed = true;
        activeProtocol = CashProtocol.ict;
        _emitStatus('cash_enabled_ict');
        i += 1;
        continue;
      }
      if (activeProtocol == CashProtocol.ict && b == 0x5E) {
        _emitStatus('cash_inhibited');
        i += 1;
        continue;
      }

      // MDB232 report WITH device-id prefix: 0x30 then status / bill byte.
      if (activeProtocol != CashProtocol.ict && b == 0x30 && i + 1 < _rx.length) {
        final status = _rx[i + 1] & 0xFF;
        final bill = (status & 0x80) != 0;
        final known = bill || status == 0x06 || status == 0x09 || status == 0x0B;
        if (!known) {
          i += 1;
          continue;
        }
        _handleMdbStatus(status);
        i += 2;
        continue;
      }

      // MDB232 report WITHOUT a prefix: some firmware polls back the bare
      // bill byte 1yyyxxxx. 0x8X stacked, 0x9X escrow, 0xAX returned.
      if (activeProtocol != CashProtocol.ict && (b & 0x80) != 0) {
        _handleMdbStatus(b);
        i += 1;
        continue;
      }

      // Bare "disabled" status — re-enable so the roller keeps pulling.
      if (activeProtocol != CashProtocol.ict && b == 0x09) {
        unawaited(_mdbEnable());
        _emitStatus('cash_was_disabled_rearm');
        i += 1;
        continue;
      }

      // Lone ICT bill type without 0x81 (some clones).
      if (activeProtocol == CashProtocol.ict && b >= 0x40 && b <= 0x44) {
        final egp = _denomForIndex(b - 0x40);
        unawaited(_handleEscrowCredit(egp, ict: true));
        i += 1;
        continue;
      }

      i += 1;
    }
    if (i > 0) {
      _rx.removeRange(0, i);
    }
  }

  Future<void> _handleEscrowCredit(int egp, {required bool ict}) async {
    var credit = egp;
    if (credit <= 0) {
      credit = noteEgp > 0 ? noteEgp : 50;
    }
    // Pull & stack while we still need money (overpay by one note is OK).
    final stillNeed = targetEgp <= 0 || insertedEgp < targetEgp;
    if (stillNeed) {
      if (ict) {
        await _write(const <int>[0x02]); // Accept / stack
      } else {
        await _write(const <int>[0x35, 0x01]); // Escrow stack
      }
      _addCredit(credit);
      _emitStatus('cash_accepted:$credit');
    } else {
      if (ict) {
        await _write(const <int>[0x0F]); // Reject
      } else {
        await _write(const <int>[0x35, 0x00]);
      }
      _emitStatus('cash_rejected:$credit');
    }
  }

  void _addCredit(int egp) {
    if (egp <= 0) {
      return;
    }
    insertedEgp += egp;
    if (!_credits.isClosed) {
      _credits.add(insertedEgp);
    }
  }

  void _handleMdbStatus(int status) {
    final bill = (status & 0x80) != 0;
    final route = (status >> 4) & 0x07;
    final type = status & 0x0F;
    if (status == 0x09 || route == 0x04) {
      // Disabled / inhibited — re-enable immediately.
      unawaited(_mdbEnable());
      _emitStatus('cash_was_disabled_rearm');
      return;
    }
    if (!bill) {
      return;
    }
    switch (route) {
      case 0x01: // Escrow — decide stack or return.
        final egp = _denomForIndex(type);
        final stillNeed = targetEgp <= 0 || insertedEgp < targetEgp;
        if (stillNeed) {
          unawaited(_write(const <int>[0x35, 0x01]));
          _emitStatus('cash_escrow_accept:$egp');
        } else {
          unawaited(_write(const <int>[0x35, 0x00]));
          _emitStatus('cash_escrow_reject:$egp');
        }
        break;
      case 0x00: // Stacked — count the credit once.
        _addCredit(_denomForIndex(type));
        _emitStatus('cash_stacked:${_denomForIndex(type)}');
        break;
      case 0x02: // Returned to customer.
        _emitStatus('cash_returned:${_denomForIndex(type)}');
        break;
      default:
        break;
    }
  }

  void _parseModbus() {
    var i = 0;
    while (i < _rx.length) {
      if ((_rx[i] & 0xFF) != 0x01) {
        i += 1;
        continue;
      }
      if (i + 1 >= _rx.length) {
        break; // need the function byte
      }
      final func = _rx[i + 1] & 0xFF;
      int frameLen;
      if (func == 0x03 || func == 0x04) {
        if (i + 2 >= _rx.length) {
          break; // need byte count
        }
        final bc = _rx[i + 2] & 0xFF;
        frameLen = 3 + bc + 2;
      } else if (func == 0x05 || func == 0x06 || func == 0x10) {
        frameLen = 8;
      } else if ((func & 0x80) != 0) {
        frameLen = 5; // exception response
      } else {
        i += 1;
        continue;
      }
      if (i + frameLen > _rx.length) {
        break; // wait for the rest of the frame
      }
      final frame = _rx.sublist(i, i + frameLen);
      final crc = _crc16(frame.sublist(0, frameLen - 2));
      final okCrc = (frame[frameLen - 2] & 0xFF) == (crc & 0xFF) &&
          (frame[frameLen - 1] & 0xFF) == ((crc >> 8) & 0xFF);
      if (!okCrc) {
        i += 1;
        continue;
      }
      _mdbAnswer = true;
      _recordFrame(frame);
      if (func == 0x03 || func == 0x04) {
        final bc = frame[2] & 0xFF;
        final regs = <int>[];
        for (var r = 3; r + 1 < 3 + bc; r += 2) {
          regs.add(((frame[r] & 0xFF) << 8) | (frame[r + 1] & 0xFF));
        }
        _onModbusRegs(regs);
      }
      i += frameLen;
    }
    if (i > 0) {
      _rx.removeRange(0, i);
    }
    if (_rx.length > 512) {
      _rx.removeRange(0, _rx.length - 256);
    }
  }

  void _recordFrame(List<int> frame) {
    final hex = frame
        .map((b) => (b & 0xFF).toRadixString(16).padLeft(2, '0'))
        .join(' ');
    _captureFrames.add(hex);
    if (_captureFrames.length > 24) {
      _captureFrames.removeRange(0, _captureFrames.length - 24);
    }
  }

  void _onModbusRegs(List<int> regs) {
    _mbPrevRegs = _mbRegs.isEmpty ? regs : _mbRegs;
    _mbRegs = regs;
    _emitStatus('cash_regs:${regs.join(',')}');
    // Credit detection: a register rising from 0 to a positive value marks a
    // freshly accepted note. Many MDB-to-MODBUS adapters clear the value
    // register back to 0 once the host has read it, so an edge is one note.
    final n = regs.length < _mbPrevRegs.length ? regs.length : _mbPrevRegs.length;
    for (var r = 0; r < n; r++) {
      final now = regs[r];
      final was = _mbPrevRegs[r];
      if (was == 0 && now > 0) {
        final egp = _mapModbusValue(now);
        if (egp > 0) {
          final stillNeed = targetEgp <= 0 || insertedEgp < targetEgp;
          if (stillNeed) {
            _addCredit(egp);
            _emitStatus('cash_accepted:$egp');
          } else {
            _emitStatus('cash_rejected:$egp');
          }
        }
      }
    }
  }

  /// Map a raw register value to an EGP denomination.
  int _mapModbusValue(int value) {
    if (denominations.contains(value)) {
      return value; // register already holds EGP (5/10/20/50/100/200)
    }
    // "Mdb factor 0.01" → value is in minor units (e.g. 1000 => 10.00 EGP).
    if (value % 100 == 0) {
      final egp = value ~/ 100;
      if (denominations.contains(egp)) {
        return egp;
      }
    }
    // Fall back to the configured default note.
    return noteEgp > 0 ? noteEgp : 50;
  }

  bool _looksLikeMdb(List<int> bytes) {
    for (final byte in bytes) {
      final value = byte & 0xFF;
      if (value == 0x00 || value == 0x30) {
        return true;
      }
    }
    return false;
  }

  int _denomForIndex(int index) {
    if (index >= 0 && index < denominations.length) {
      final value = denominations[index];
      if (value > 0) {
        return value;
      }
    }
    return noteEgp > 0 ? noteEgp : 50;
  }

  Future<void> _write(List<int> data) async {
    if (!opened || data.isEmpty) {
      return;
    }
    try {
      final error = await _methods.invokeMethod<String>('write', <String, Object>{
        'data': Uint8List.fromList(data),
      });
      if (error != null && error.isNotEmpty) {
        lastWriteError = error;
        _emitStatus('cash_write_failed:$error');
        return;
      }
      commandsSent += 1;
      lastWriteError = null;
    } on MissingPluginException {
      lastWriteError = 'plugin';
    } on PlatformException catch (error) {
      lastWriteError = error.message;
    }
  }

  Future<void> _clearRx() async {
    _rx.clear();
    try {
      await _methods.invokeMethod<void>('clearRx');
    } on MissingPluginException {
      // Ignored.
    } on PlatformException {
      // Ignored.
    }
  }

  void _emitStatus(String value) {
    lastStatus = value;
    if (!_status.isClosed) {
      _status.add(value);
    }
  }

  void reset() {
    insertedEgp = 0;
  }

  Future<void> disarm() async {
    armed = false;
    _keepAlive?.cancel();
    _keepAlive = null;
    if (!opened) {
      return;
    }
    if (activeProtocol == CashProtocol.ict) {
      await _ictDisable();
    } else if (activeProtocol == CashProtocol.modbus) {
      await _modbusDisable();
    } else {
      await _mdbDisable();
    }
    _emitStatus('cash_disarmed');
  }

  Future<void> close() async {
    await disarm();
    _poll?.cancel();
    _poll = null;
    opened = false;
    try {
      await _methods.invokeMethod<void>('close');
    } on MissingPluginException {
      // Ignored.
    } on PlatformException {
      // Ignored.
    }
    port = null;
  }
}
