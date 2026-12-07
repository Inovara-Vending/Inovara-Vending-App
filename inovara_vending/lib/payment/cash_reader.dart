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
    this.protocol = CashProtocol.auto,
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
  String? port;
  String lastStatus = '';
  int insertedEgp = 0;
  int targetEgp = 0;
  CashProtocol activeProtocol = CashProtocol.mdb232;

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

    for (final path in candidates) {
      final parity = protocol == CashProtocol.ict ? 'even' : 'none';
      if (await _tryOpen(path, baud: baud, parity: parity)) {
        return true;
      }
      // Auto: also try even parity (ICT) if none failed.
      if (protocol == CashProtocol.auto &&
          await _tryOpen(path, baud: baud, parity: 'even')) {
        return true;
      }
    }
    _emitStatus('cash_offline');
    return false;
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
    activeProtocol = protocol == CashProtocol.ict ? CashProtocol.ict : CashProtocol.mdb232;

    if (protocol == CashProtocol.auto || protocol == CashProtocol.mdb232) {
      await _mdbInitAndEnable();
    }
    if (protocol == CashProtocol.auto || protocol == CashProtocol.ict) {
      await _ictEnable();
    }

    armed = true;
    _poll?.cancel();
    _keepAlive?.cancel();
    _poll = Timer.periodic(const Duration(milliseconds: 150), (_) => _tick());
    _keepAlive = Timer.periodic(const Duration(seconds: 2), (_) => _rearm());
    _emitStatus('cash_armed');
    return true;
  }

  Future<void> _mdbInitAndEnable() async {
    // MDB-RS232 typical bring-up so the motor will pull notes.
    await _write(const <int>[0x30]); // RESET
    await Future<void>.delayed(const Duration(milliseconds: 120));
    await _write(const <int>[0x31]); // SETUP
    await Future<void>.delayed(const Duration(milliseconds: 80));
    await _write(const <int>[0x33]); // POLL
    await Future<void>.delayed(const Duration(milliseconds: 80));
    // Enable all bill types + escrow.
    await _write(const <int>[0x34, 0xFF, 0xFF, 0xFF, 0xFF]);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await _write(const <int>[0x33]);
  }

  Future<void> _ictEnable() async {
    await _write(const <int>[0x3E]); // Enable
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await _write(const <int>[0x0C]); // Status poll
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
    if (protocol != CashProtocol.ict) {
      await _write(const <int>[0x34, 0xFF, 0xFF, 0xFF, 0xFF]);
      await _write(const <int>[0x33]);
    }
    if (protocol != CashProtocol.mdb232) {
      await _write(const <int>[0x3E]);
    }
  }

  Future<void> _tick() async {
    if (!opened || !armed) {
      return;
    }
    if (protocol != CashProtocol.ict) {
      // Continuous MDB poll keeps the adapter alive.
      await _write(const <int>[0x33]);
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

      // ICT power-up → must reply 0x02 or unit stays idle.
      if (b == 0x80 || b == 0x8F) {
        unawaited(_write(const <int>[0x02]));
        activeProtocol = CashProtocol.ict;
        i += 1;
        continue;
      }

      // ICT: bill validated then type byte.
      if (b == 0x81 && i + 1 < _rx.length) {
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
      if (b == 0x3E) {
        armed = true;
        activeProtocol = CashProtocol.ict;
        _emitStatus('cash_enabled_ict');
        i += 1;
        continue;
      }
      if (b == 0x5E) {
        _emitStatus('cash_inhibited');
        i += 1;
        continue;
      }

      // MDB232: device id 0x30 + status/bill byte.
      if (b == 0x30 && i + 1 < _rx.length) {
        final status = _rx[i + 1] & 0xFF;
        activeProtocol = CashProtocol.mdb232;
        final route = (status >> 4) & 0x0F;
        final type = status & 0x0F;
        if (status == 0x09) {
          // Disabled — re-enable immediately.
          unawaited(_write(const <int>[0x34, 0xFF, 0xFF, 0xFF, 0xFF]));
          _emitStatus('cash_was_disabled_rearm');
        } else if (route == 0x2) {
          // Escrow: command stack so the roller keeps pulling / finishes.
          // Credit is applied on the following stacked event to avoid double count.
          final egp = _denomForIndex(type);
          final stillNeed = targetEgp <= 0 || insertedEgp < targetEgp;
          if (stillNeed) {
            unawaited(_write(const <int>[0x35, 0x01]));
            _emitStatus('cash_escrow_accept:$egp');
          } else {
            unawaited(_write(const <int>[0x35, 0x00]));
            _emitStatus('cash_escrow_reject:$egp');
          }
        } else if (route == 0x1 || (status & 0x80) != 0) {
          // Stacked / bill event — count once here.
          _addCredit(_denomForIndex(type));
          _emitStatus('cash_stacked:${_denomForIndex(type)}');
        }
        i += 2;
        continue;
      }

      // Lone ICT bill type without 0x81 (some clones).
      if (b >= 0x40 && b <= 0x44) {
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
      await _methods.invokeMethod<String>('write', <String, Object>{
        'data': Uint8List.fromList(data),
      });
    } on MissingPluginException {
      // Ignored.
    } on PlatformException {
      // Ignored.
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
    await _mdbDisable();
    await _ictDisable();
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
