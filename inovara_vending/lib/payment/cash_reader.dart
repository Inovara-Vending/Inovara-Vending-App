import 'dart:async';

import 'package:flutter/services.dart';

/// Reads bill-acceptor pulses from a second serial port (MDB232 / cash UART).
///
/// Orange juice control stays on the main RS232 link. Cash usually comes on
/// another UART. Until the exact bill frame format is confirmed, any non-empty
/// packet on the cash port adds [noteEgp] to the inserted total.
class CashReader {
  CashReader({
    MethodChannel? methods,
    this.noteEgp = 50,
  }) : _methods = methods ?? const MethodChannel('com.inovara.vending/cash');

  final MethodChannel _methods;
  final int noteEgp;

  final StreamController<int> _credits = StreamController<int>.broadcast();
  Timer? _poll;
  bool opened = false;
  String? port;
  int insertedEgp = 0;

  Stream<int> get credits => _credits.stream;

  Future<bool> open(String path, {int baud = 9600}) async {
    await close();
    try {
      final error = await _methods.invokeMethod<String>('open', <String, Object>{
        'path': path,
        'baud': baud,
      });
      if (error != null && error.isNotEmpty) {
        return false;
      }
      opened = true;
      port = path;
      insertedEgp = 0;
      _poll = Timer.periodic(const Duration(milliseconds: 200), (_) => _drain());
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> _drain() async {
    if (!opened) {
      return;
    }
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
      final add = _parseCredit(bytes);
      if (add > 0) {
        insertedEgp += add;
        _credits.add(insertedEgp);
      }
    } on MissingPluginException {
      // Ignored.
    } on PlatformException {
      // Ignored.
    }
  }

  int _parseCredit(Uint8List bytes) {
    // Prefer explicit little-endian uint16/uint32 amount in piasters when length matches.
    if (bytes.length == 2) {
      final piasters = bytes[0] | (bytes[1] << 8);
      if (piasters > 0 && piasters < 100000) {
        return (piasters / 100).round().clamp(1, 1000);
      }
    }
    if (bytes.length == 4) {
      final piasters = bytes[0] | (bytes[1] << 8) | (bytes[2] << 16) | (bytes[3] << 24);
      if (piasters > 0 && piasters < 1000000) {
        return (piasters / 100).round().clamp(1, 5000);
      }
    }
    // Pulse-style acceptor: any activity counts as one configured note.
    return noteEgp > 0 ? noteEgp : 50;
  }

  void reset() {
    insertedEgp = 0;
  }

  Future<void> close() async {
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
