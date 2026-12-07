import 'dart:async';

import 'package:flutter/services.dart';

enum CashProtocol { auto, mdb232, ict }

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
    this.protocol = CashProtocol.mdb232,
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
  CashProtocol activeProtocol = CashProtocol.mdb232;
  bool _mdbAnswer = false;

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
        activeProtocol = ict ? CashProtocol.ict : CashProtocol.mdb232;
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
    return <({String parity, CashProtocol proto})>[
      (parity: 'none', proto: CashProtocol.mdb232),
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
    } else {
      await _mdbEnable();
      await _mdbPoll();
    }
  }

  Future<void> _tick() async {
    if (!opened || !armed) {
      return;
    }
    if (activeProtocol != CashProtocol.ict) {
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
