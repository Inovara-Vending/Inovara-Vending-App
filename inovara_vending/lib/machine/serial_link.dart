import 'dart:async';

import 'package:flutter/services.dart';

import 'orange_protocol.dart';

class SerialLink {
  SerialLink({
    MethodChannel? methods,
    EventChannel? events,
  })  : _methods = methods ?? const MethodChannel('com.inovara.vending/serial'),
        _events = events ?? const EventChannel('com.inovara.vending/serial-events');

  final MethodChannel _methods;
  final EventChannel _events;
  final FrameParser _parser = FrameParser();
  StreamSubscription<dynamic>? _subscription;
  final StreamController<OrangeFrame> _frames = StreamController<OrangeFrame>.broadcast();
  final StreamController<String> _log = StreamController<String>.broadcast();

  Stream<OrangeFrame> get frames => _frames.stream;
  Stream<String> get log => _log.stream;
  bool connected = false;
  String? port;

  Future<List<String>> listPorts() async {
    try {
      final result = await _methods.invokeMethod<List<dynamic>>('listPorts');
      return result?.map((item) => item.toString()).toList() ?? const <String>[];
    } on MissingPluginException {
      return const <String>['/dev/ttyS1', '/dev/ttyS3', '/dev/ttyS4'];
    }
  }

  Future<void> open(String path) async {
    await _subscription?.cancel();
    try {
      _subscription = _events.receiveBroadcastStream().listen((event) {
        final bytes = event is Uint8List ? event : Uint8List.fromList((event as List).cast<int>());
        _log.add('RX ${_hex(bytes)}');
        for (final frame in _parser.add(bytes)) {
          _frames.add(frame);
        }
      }, onError: (Object error) {
        _log.add(error.toString());
      });
    } on MissingPluginException {
      _subscription = null;
    }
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
    _log.add('Open $path at 115200 8N1');
  }

  Future<void> send(Uint8List frame) async {
    _log.add('TX ${_hex(frame)}');
    final error = await _methods.invokeMethod<String>('write', <String, Object>{
      'data': frame,
    });
    if (error != null && error.isNotEmpty) {
      throw SerialException(error);
    }
  }

  Future<void> close() async {
    connected = false;
    port = null;
    try {
      await _methods.invokeMethod<void>('close');
    } on MissingPluginException {
      // The widget test has no Android serial port.
    }
    await _subscription?.cancel();
    _subscription = null;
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
