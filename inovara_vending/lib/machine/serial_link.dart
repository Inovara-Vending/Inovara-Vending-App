import 'dart:async';

import 'package:flutter/services.dart';

import 'orange_protocol.dart';

class SerialLink {
  SerialLink({
    MethodChannel? methods,
  }) : _methods = methods ?? const MethodChannel('com.inovara.vending/serial');

  final MethodChannel _methods;
  final FrameParser _parser = FrameParser();
  final StreamController<OrangeFrame> _frames = StreamController<OrangeFrame>.broadcast();
  final StreamController<String> _log = StreamController<String>.broadcast();

  Stream<OrangeFrame> get frames => _frames.stream;
  Stream<String> get log => _log.stream;
  bool connected = false;
  bool machineAlive = false;
  String? port;
  String lastTx = '';
  String lastRx = '';
  String lastFrame = '';

  Future<List<String>> listPorts() async {
    try {
      final result = await _methods.invokeMethod<List<dynamic>>('listPorts');
      return result?.map((item) => item.toString()).toList() ?? const <String>[];
    } on MissingPluginException {
      return const <String>['/dev/ttyS1', '/dev/ttyS3', '/dev/ttyS4'];
    }
  }

  Future<void> open(String path) async {
    machineAlive = false;
    String? error;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        error = await _methods.invokeMethod<String>('open', <String, Object>{
          'path': path,
          'baud': 115200,
        });
        break;
      } on MissingPluginException {
        if (attempt == 1) {
          rethrow;
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
    }
    if (error != null && error.isNotEmpty) {
      throw SerialException(error);
    }
    connected = true;
    port = path;
    _parser.clear();
    _log.add('Open $path at 115200 8N1');
  }

  /// Opens [path], sends a status query, and waits for any reply frame.
  Future<bool> openAndProbe(String path, {Duration timeout = const Duration(seconds: 2)}) async {
    await open(path);
    return probe(timeout: timeout);
  }

  Future<bool> probe({Duration timeout = const Duration(seconds: 2)}) async {
    if (!connected) {
      return false;
    }
    final reply = await sendAndWait(OrangeCommands.queryStatus(), timeout: timeout);
    machineAlive = reply != null;
    if (!machineAlive) {
      _log.add('No reply from machine on $port');
    }
    return machineAlive;
  }

  Future<void> send(Uint8List frame) async {
    lastTx = _hex(frame);
    _log.add('TX $lastTx');
    final error = await _methods.invokeMethod<String>('write', <String, Object>{
      'data': frame,
    });
    if (error != null && error.isNotEmpty) {
      throw SerialException(error);
    }
  }

  Future<OrangeFrame?> sendAndWait(Uint8List frame, {Duration timeout = const Duration(seconds: 2)}) async {
    OrangeFrame? got;
    final subscription = frames.listen((frame) {
      got ??= frame;
    });
    try {
      await send(frame);
      final deadline = DateTime.now().add(timeout);
      while (got == null && DateTime.now().isBefore(deadline)) {
        await _pullBytes();
        if (got != null) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      return got;
    } finally {
      await subscription.cancel();
    }
  }

  Future<void> close() async {
    connected = false;
    machineAlive = false;
    port = null;
    try {
      await _methods.invokeMethod<void>('close');
    } on MissingPluginException {
      // The widget test has no Android serial port.
    }
  }

  Future<void> _pullBytes() async {
    try {
      final result = await _methods.invokeMethod<dynamic>('drain');
      if (result == null) {
        return;
      }
      final bytes = result is Uint8List
          ? result
          : Uint8List.fromList((result as List).cast<int>());
      if (bytes.isNotEmpty) {
        _onBytes(bytes);
      }
    } on MissingPluginException {
      // Ignored on widget tests.
    } on PlatformException {
      // Older builds without drain.
    }
  }

  void _onBytes(Uint8List bytes) {
    if (bytes.isEmpty) {
      return;
    }
    lastRx = _hex(bytes);
    _log.add('RX $lastRx');
    for (final frame in _parser.add(bytes)) {
      machineAlive = true;
      lastFrame = describeFrame(frame);
      _frames.add(frame);
    }
  }

  static String _hex(List<int> bytes) =>
      bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join(' ');
}

class SerialException implements Exception {
  SerialException(this.message);
  final String message;

  @override
  String toString() => message;
}
