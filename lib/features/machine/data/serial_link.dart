import 'dart:async';

import 'package:flutter/services.dart';

import '../domain/orange_protocol.dart';

class CommandResult {
  CommandResult({
    required this.sent,
    required this.txHex,
    required this.rxHex,
    required this.frames,
    required this.timedOut,
  });

  final bool sent;
  final String txHex;
  final String rxHex;
  final List<OrangeFrame> frames;
  final bool timedOut;

  bool get hasReply => frames.isNotEmpty;

  String get summary {
    if (!sent) {
      return 'الأمر ما اتبعتش';
    }
    if (frames.isEmpty) {
      return 'اتبعت ومفيش رد جديد';
    }
    return frames.map(describeFrame).join(' | ');
  }
}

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
    lastTx = '';
    lastRx = '';
    lastFrame = '';
    _log.add('Open $path at 115200 8N1');
  }

  Future<bool> openAndProbe(String path, {Duration timeout = const Duration(seconds: 3)}) async {
    await open(path);
    return probe(timeout: timeout);
  }

  Future<bool> probe({Duration timeout = const Duration(seconds: 3)}) async {
    if (!connected) {
      return false;
    }
    final result = await sendAndWait(OrangeCommands.queryStatus(), timeout: timeout);
    machineAlive = result.hasReply;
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

  /// Sends [frame], waits for fresh RX only, and returns every parsed frame.
  Future<CommandResult> sendAndWait(
    Uint8List frame, {
    Duration timeout = const Duration(seconds: 3),
    int? expectCommand,
  }) async {
    final collected = <OrangeFrame>[];
    final subscription = frames.listen(collected.add);
    final rxChunks = <int>[];
    try {
      _parser.clear();
      lastRx = '';
      lastFrame = '';
      try {
        await _methods.invokeMethod<void>('clearRx');
      } on MissingPluginException {
        // Older builds clear RX inside write.
      } on PlatformException {
        // Older builds clear RX inside write.
      }
      await send(frame);
      // Give the MCU a short turnaround after TX before polling RX.
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final deadline = DateTime.now().add(timeout);
      while (DateTime.now().isBefore(deadline)) {
        final chunk = await _pullBytes();
        if (chunk != null && chunk.isNotEmpty) {
          rxChunks.addAll(chunk);
        }
        if (expectCommand != null) {
          if (collected.any((item) => item.command == expectCommand)) {
            break;
          }
        } else if (collected.isNotEmpty) {
          // Status query returns two frames (lock + error). Keep listening a bit.
          await Future<void>.delayed(const Duration(milliseconds: 120));
          final extra = await _pullBytes();
          if (extra != null && extra.isNotEmpty) {
            rxChunks.addAll(extra);
          }
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 80));
      }
      // Final sweep for late multi-frame replies.
      final late = await _pullBytes();
      if (late != null && late.isNotEmpty) {
        rxChunks.addAll(late);
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final last = await _pullBytes();
      if (last != null && last.isNotEmpty) {
        rxChunks.addAll(last);
      }

      if (rxChunks.isNotEmpty) {
        lastRx = _hex(rxChunks);
      }
      if (collected.isNotEmpty) {
        machineAlive = true;
        lastFrame = collected.map(describeFrame).join(' | ');
      }
      return CommandResult(
        sent: true,
        txHex: lastTx,
        rxHex: lastRx,
        frames: List<OrangeFrame>.from(collected),
        timedOut: collected.isEmpty,
      );
    } finally {
      await subscription.cancel();
    }
  }

  Future<CommandResult> pulseDebug(
    int action, {
    Duration hold = const Duration(milliseconds: 1800),
  }) async {
    // Accept any fresh frame. Some boards ack debug with 0x04, others with 0x02.
    final onResult = await sendAndWait(
      OrangeCommands.debug(action, true),
      timeout: const Duration(seconds: 3),
    );
    await Future<void>.delayed(hold);
    final offResult = await sendAndWait(
      OrangeCommands.debug(action, false),
      timeout: const Duration(seconds: 2),
    );
    final frames = <OrangeFrame>[...onResult.frames, ...offResult.frames];
    return CommandResult(
      sent: onResult.sent && offResult.sent,
      txHex: 'ON ${onResult.txHex} / OFF ${offResult.txHex}',
      rxHex: [onResult.rxHex, offResult.rxHex].where((item) => item.isNotEmpty).join(' / '),
      frames: frames,
      timedOut: frames.isEmpty,
    );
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

  Future<Uint8List?> _pullBytes() async {
    try {
      final result = await _methods.invokeMethod<dynamic>('drain');
      if (result == null) {
        return null;
      }
      final bytes = result is Uint8List
          ? result
          : Uint8List.fromList((result as List).cast<int>());
      if (bytes.isNotEmpty) {
        _onBytes(bytes);
        return bytes;
      }
    } on MissingPluginException {
      // Ignored on widget tests.
    } on PlatformException {
      // Older builds without drain.
    }
    return null;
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
