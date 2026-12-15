import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/localization/kiosk_text.dart';
import '../../cloud/data/cloud_sync.dart';
import '../../machine/data/serial_link.dart';
import '../../machine/domain/orange_protocol.dart';
import '../../payment/data/cash_reader.dart';
import '../../payment/data/free_mode.dart';
import '../../payment/data/machine_settings.dart';
import '../../payment/data/paymob.dart';

class ServicePage extends StatefulWidget {
  const ServicePage({super.key, required this.link, this.lang = AppLang.ar, this.cloud});

  final SerialLink link;
  final AppLang lang;
  final CloudSync? cloud;

  @override
  State<ServicePage> createState() => _ServicePageState();
}

class _ServicePageState extends State<ServicePage> {
  StreamSubscription<String>? _logs;
  final List<String> _history = <String>[];
  final Map<String, String> _actionStatus = <String, String>{};
  final TextEditingController _apiBase = TextEditingController(
    text: 'https://vending-api.inovara.net/api/v1/device',
  );
  final TextEditingController _machineUser = TextEditingController(text: 'machine_demo');
  final TextEditingController _machinePass = TextEditingController(text: 'machine123');
  final TextEditingController _price1 = TextEditingController();
  final TextEditingController _price2 = TextEditingController();
  final TextEditingController _price3 = TextEditingController();
  final TextEditingController _supportPhone = TextEditingController();
  final TextEditingController _supportEmail = TextEditingController();
  final TextEditingController _cashBaudField = TextEditingController(text: '9600');
  final TextEditingController _cashNoteField = TextEditingController(text: '50');
  final TextEditingController _cashDenomsField = TextEditingController(text: '5, 10, 20, 50, 100, 200');
  String _cashPort = '/dev/ttyS4';
  String _cashProtocol = 'modbus';
  bool _settingsReady = false;
  String? _settingsNote;
  bool _busy = false;
  bool _freeMode = false;
  String _banner = 'اضغط فحص المنافذ، بعدين جرب الأوامر. الحالة تحت كل زر.';

  static const MethodChannel _cashChannel = MethodChannel('com.inovara.vending/cash');

  SerialLink get link => widget.link;

  @override
  void initState() {
    super.initState();
    unawaited(_loadFreeMode());
    unawaited(_loadSettings());
    _logs = link.log.listen((line) {
      if (mounted) {
        setState(() => _pushHistory(line));
      }
    });
    final cloud = widget.cloud;
    if (cloud != null) {
      unawaited(cloud.session.load().then((_) {
        if (!mounted) {
          return;
        }
        if (cloud.session.apiBaseUrl != null) {
          _apiBase.text = cloud.session.apiBaseUrl!;
        }
        if (cloud.session.username != null) {
          _machineUser.text = cloud.session.username!;
        }
        setState(() {
          _actionStatus['cloudJoin'] = cloud.session.isJoined
              ? 'Joined ${cloud.session.machineUuid}'
              : 'Not joined';
        });
      }));
    }
  }

  @override
  void dispose() {
    _logs?.cancel();
    _apiBase.dispose();
    _machineUser.dispose();
    _machinePass.dispose();
    _price1.dispose();
    _price2.dispose();
    _price3.dispose();
    _supportPhone.dispose();
    _supportEmail.dispose();
    _cashBaudField.dispose();
    _cashNoteField.dispose();
    _cashDenomsField.dispose();
    super.dispose();
  }

  Future<void> _loadFreeMode() async {
    final enabled = await FreeModeStore.load();
    if (mounted) {
      setState(() => _freeMode = enabled);
    }
  }

  String _s(String key) => KioskStrings.of(widget.lang, key);

  Future<void> _loadSettings() async {
    try {
      var config = await MachineConfig.load();
      final cloud = widget.cloud;
      if (cloud != null) {
        await cloud.session.load();
        config = cloud.mergeConfig(config);
      }
      if (!mounted) {
        return;
      }
      final prices = config.cupPrices;
      final protocol = config.cashProtocol.trim().toLowerCase();
      setState(() {
        _price1.text = '${prices.isNotEmpty ? prices[0] : config.priceEgp}';
        _price2.text = '${prices.length > 1 ? prices[1] : config.priceEgp * 2}';
        _price3.text = '${prices.length > 2 ? prices[2] : config.priceEgp * 3}';
        _supportPhone.text = config.supportPhone;
        _supportEmail.text = config.supportEmail;
        _cashBaudField.text = '${config.cashBaud}';
        _cashNoteField.text = '${config.cashNoteEgp}';
        _cashDenomsField.text = config.cashDenoms.join(', ');
        _cashPort = config.cashPort;
        _cashProtocol = switch (protocol) {
          'ict' => 'ict',
          'mdb' || 'mdb232' => 'mdb232',
          'auto' => 'auto',
          _ => 'modbus',
        };
        _settingsReady = true;
      });
    } on Object catch (error) {
      if (mounted) {
        setState(() => _settingsNote = _shortError(error));
      }
    }
  }

  Future<void> _persistSettings() async {
    final p1 = int.tryParse(_price1.text.trim());
    final p2 = int.tryParse(_price2.text.trim());
    final p3 = int.tryParse(_price3.text.trim());
    if (p1 == null || p2 == null || p3 == null || p1 < 1 || p2 < 1 || p3 < 1) {
      setState(() => _settingsNote = _s('settingsPriceInvalid'));
      return;
    }
    final baud = int.tryParse(_cashBaudField.text.trim()) ?? 9600;
    final note = int.tryParse(_cashNoteField.text.trim()) ?? 50;
    final denoms = _cashDenomsField.text
        .split(',')
        .map((part) => int.tryParse(part.trim()))
        .whereType<int>()
        .where((value) => value > 0)
        .toList();
    final local = <String, dynamic>{
      'priceEgp': p1,
      'cupPrices': <int>[p1, p2, p3],
      'supportPhone': _supportPhone.text.trim(),
      'supportEmail': _supportEmail.text.trim(),
      'cashPort': _cashPort,
      'cashBaud': baud,
      'cashProtocol': _cashProtocol,
      'cashNoteEgp': note,
      'cashDenoms': denoms.isEmpty ? <int>[5, 10, 20, 50, 100, 200] : denoms,
    };
    await MachineSettingsStore.save(local);
    final cloud = widget.cloud;
    if (cloud != null && cloud.session.isJoined) {
      try {
        final saved = await cloud.api.updateConfig(<String, Object?>{
          'price_egp': p1,
          'cup_prices': <int>[p1, p2, p3],
          'support_phone': _supportPhone.text.trim(),
          'support_email': _supportEmail.text.trim(),
          'cash_port': _cashPort,
          'cash_baud': baud,
          'cash_protocol': _cashProtocol,
          'cash_note_egp': note,
          'cash_denoms': local['cashDenoms'],
          'free_mode': _freeMode,
        });
        await cloud.session.saveRemoteConfig(saved);
        if (mounted) {
          setState(() => _settingsNote = _s('settingsSavedCloud'));
        }
      } on Object catch (error) {
        if (mounted) {
          setState(() => _settingsNote = '${_s('settingsSavedCloudFailed')} ${_shortError(error)}');
        }
      }
      return;
    }
    if (mounted) {
      setState(() => _settingsNote = _s('settingsSavedLocal'));
    }
  }

  Future<void> _setFreeMode(bool enabled) async {
    await FreeModeStore.save(enabled);
    var banner = enabled ? _s('freeOnLocal') : _s('freeOffLocal');
    final cloud = widget.cloud;
    if (cloud != null && cloud.session.isJoined) {
      try {
        final saved = await cloud.api.updateConfig(<String, Object?>{'free_mode': enabled});
        await cloud.session.saveRemoteConfig(saved);
        banner = enabled ? _s('freeOnCloud') : _s('freeOffCloud');
      } on Object catch (error) {
        banner = '${enabled ? _s('freeOnLocal') : _s('freeOffLocal')} ${_shortError(error)}';
      }
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _freeMode = enabled;
      _banner = banner;
    });
  }

  String _shortError(Object error) {
    final raw = error.toString();
    final isAr = widget.lang == AppLang.ar;
    if (raw.contains('CERTIFICATE_VERIFY_FAILED') || raw.contains('HandshakeException')) {
      return isAr
          ? 'الجهاز رفض شهادة الأمان. ثبّت نسخة 3.0.8 أو أحدث.'
          : 'This tablet rejected the server certificate. Install 3.0.8 or newer.';
    }
    if (raw.contains('SocketException') || raw.contains('Failed host lookup') || raw.contains('Network is unreachable')) {
      return isAr ? 'مفيش نت، أو عنوان الـ API غلط' : 'No network, or the API address is wrong';
    }
    return raw.replaceFirst('Exception: ', '').replaceFirst('ClientException: ', '');
  }

  void _pushHistory(String line) {
    final now = DateTime.now();
    final stamp =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    _history.insert(0, '$stamp  $line');
    if (_history.length > 50) {
      _history.removeLast();
    }
  }

  Future<void> _run(String id, String label, Future<void> Function() action) async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _actionStatus[id] = 'جاري التنفيذ...';
      _banner = label;
    });
    try {
      await action();
    } on Exception catch (error) {
      if (mounted) {
        final detail = _shortError(error);
        setState(() {
          _actionStatus[id] = 'فشل: $detail';
          _banner = '$label فشل — $detail';
          _pushHistory('$label فشل: $error');
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  void _applyResult(String id, String label, CommandResult result) {
    final text = result.hasReply
        ? 'تم — ${result.summary}\nTX ${result.txHex}\nRX ${result.rxHex}'
        : 'اتبعت — مفيش رد جديد\nTX ${result.txHex}\nRX ${result.rxHex.isEmpty ? "-" : result.rxHex}';
    setState(() {
      _actionStatus[id] = text;
      _banner = '$label: ${result.summary}';
      _pushHistory('$label => ${result.summary} | TX ${result.txHex} | RX ${result.rxHex.isEmpty ? "-" : result.rxHex}');
    });
  }

  Future<void> _send(String id, String label, Uint8List frame, {int? expectCommand}) async {
    await _run(id, label, () async {
      if (!link.connected) {
        setState(() {
          _actionStatus[id] = 'المنفذ مش مفتوح';
          _banner = 'افتح المنفذ الأول';
        });
        return;
      }
      final result = await link.sendAndWait(
        frame,
        timeout: const Duration(seconds: 3),
        expectCommand: expectCommand,
      );
      if (mounted) {
        _applyResult(id, label, result);
      }
    });
  }

  Future<void> _pulse(String id, String label, int action) async {
    await _run(id, label, () async {
      if (!link.connected) {
        setState(() {
          _actionStatus[id] = 'المنفذ مش مفتوح';
          _banner = 'افتح المنفذ الأول';
        });
        return;
      }
      final result = await link.pulseDebug(action);
      if (mounted) {
        _applyResult(id, label, result);
      }
    });
  }

  Future<void> _testDoor() async {
    await _run('doorTest', 'اختبار باب الاستلام', () async {
      if (!link.connected) {
        setState(() {
          _actionStatus['doorTest'] = 'المنفذ مش مفتوح';
          _banner = 'افتح المنفذ الأول';
        });
        return;
      }
      final enable = await link.sendAndWait(
        OrangeCommands.setParameter(0x08, 1, 0, 0),
        timeout: const Duration(seconds: 3),
        expectCommand: 0x03,
      );
      final pulse = await link.pulseDebug(0x08, hold: const Duration(seconds: 2));
      final status = await link.sendAndWait(
        OrangeCommands.queryStatus(),
        timeout: const Duration(seconds: 3),
      );
      final frames = <OrangeFrame>[...enable.frames, ...pulse.frames, ...status.frames];
      final result = CommandResult(
        sent: true,
        txHex: 'param+pulse+status',
        rxHex: [enable.rxHex, pulse.rxHex, status.rxHex].where((item) => item.isNotEmpty).join(' / '),
        frames: frames,
        timedOut: frames.isEmpty,
      );
      if (mounted) {
        _applyResult('doorTest', 'اختبار باب الاستلام', result);
      }
    });
  }

  Future<void> _connectPort(String port) async {
    await _run('connect:$port', 'توصيل $port', () async {
      final alive = await link.openAndProbe(port, timeout: const Duration(seconds: 3));
      if (!mounted) {
        return;
      }
      setState(() {
        if (alive) {
          _actionStatus['connect:$port'] = 'الماكينة رادة\n${link.lastFrame}\nRX ${link.lastRx}';
          _actionStatus['link'] = 'متصل ورادة على $port';
          _banner = 'الماكينة رادة على $port — ${link.lastFrame}';
        } else {
          _actionStatus['connect:$port'] = 'المنفذ اتفتح — مفيش رد جديد';
          _actionStatus['link'] = 'منفذ $port مفتوح بدون رد';
          _banner = 'المنفذ $port مفتوح، الماكينة مش رادة';
        }
      });
    });
  }

  Future<void> _scanAllPorts() async {
    await _run('scan', 'فحص كل المنافذ', () async {
      final listed = await link.listPorts();
      final ports = <String>{
        ...listed,
        '/dev/ttyS1',
        '/dev/ttyS3',
        '/dev/ttyS4',
        '/dev/ttyUSB0',
        '/dev/ttyUSB1',
      }.toList();
      final lines = <String>[];
      String? alivePort;
      for (final port in ports) {
        try {
          final alive = await link.openAndProbe(port, timeout: const Duration(seconds: 2));
          final line = alive ? '$port = رادة (${link.lastFrame})' : '$port = مفتوح بدون رد';
          lines.add(line);
          setState(() {
            _actionStatus['connect:$port'] = alive ? 'الماكينة رادة\n${link.lastFrame}' : 'مفتوح بدون رد';
          });
          if (alive) {
            alivePort = port;
            break;
          }
        } on Exception catch (error) {
          lines.add('$port = فشل ($error)');
          setState(() => _actionStatus['connect:$port'] = 'فشل: $error');
        }
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _actionStatus['scan'] = lines.join('\n');
        if (alivePort != null) {
          _actionStatus['link'] = 'متصل ورادة على $alivePort';
          _banner = 'الماكينة رادة على $alivePort';
        } else {
          _actionStatus['link'] = 'مفيش منفذ راد';
          _banner = 'مفيش منفذ رجّع رد من الماكينة';
        }
        _pushHistory('scan:\n${lines.join('\n')}');
      });
    });
  }

  Future<void> _disconnect() async {
    await _run('disconnect', 'قطع الاتصال', () async {
      await link.close();
      if (!mounted) {
        return;
      }
      setState(() {
        _actionStatus['disconnect'] = 'تم القطع';
        _actionStatus['link'] = 'غير متصل';
        _banner = 'الاتصال اتقفل';
      });
    });
  }

  Future<void> _joinCloud() async {
    final cloud = widget.cloud;
    if (cloud == null) {
      setState(() {
        _actionStatus['cloudJoin'] = 'Cloud sync not available';
        _banner = 'Cloud sync missing';
      });
      return;
    }
    await _run('cloudJoin', 'انضمام الماكينة للسحابة', () async {
      await cloud.api.login(
        apiBaseUrl: _apiBase.text.trim(),
        username: _machineUser.text.trim(),
        password: _machinePass.text,
      );
      await cloud.start();
      if (!mounted) {
        return;
      }
      setState(() {
        _actionStatus['cloudJoin'] =
            'Joined ${cloud.session.machineUuid}\nBase ${cloud.session.apiBaseUrl}';
        _banner = 'الماكينة انضمت للـ SaaS بنجاح';
      });
    });
  }

  Future<void> _leaveCloud() async {
    final cloud = widget.cloud;
    if (cloud == null) {
      return;
    }
    await _run('cloudLeave', 'قطع السحابة', () async {
      await cloud.session.clear();
      await cloud.dispose();
      if (!mounted) {
        return;
      }
      setState(() {
        _actionStatus['cloudLeave'] = 'تم';
        _actionStatus['cloudJoin'] = 'Not joined';
        _banner = 'السحابة اتقفلت على الجهاز';
      });
    });
  }

  Future<void> _scanCashPorts() async {
    await _run('cashScan', 'فحص منافذ الكاش', () async {
      final config = await MachineConfig.load();
      final juicePort = link.port ?? '/dev/ttyS3';

      // Real ports from the OS, plus the common names, minus the juice port.
      final discovered = <String>{};
      try {
        final list = await _cashChannel.invokeMethod<dynamic>('listPorts');
        if (list is List) {
          discovered.addAll(list.map((e) => e.toString()));
        }
      } on PlatformException {
        // Ignored.
      } on MissingPluginException {
        // Ignored.
      }
      final candidates = <String>{
        config.cashPort,
        ...discovered,
        '/dev/ttyS0',
        '/dev/ttyS1',
        '/dev/ttyS2',
        '/dev/ttyS4',
        '/dev/ttyUSB0',
        '/dev/ttyUSB1',
        '/dev/ttyACM0',
        '/dev/ttyACM1',
      }.where((p) => p.isNotEmpty && p != juicePort).toList();

      final lines = <String>[];
      lines.add('منافذ موجودة: ${discovered.isEmpty ? '؟' : discovered.join(', ')}');
      String? hit;
      for (final port in candidates) {
        final result = await _probeCashPort(port, 9600);
        final answered = RegExp(r'[0-9a-f]{2} ').hasMatch(result);
        lines.add('$port → $result${answered ? ' ✅' : ''}');
        if (answered) {
          hit ??= port;
        }
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _actionStatus['cashScan'] = lines.join('\n');
        _banner = hit != null
            ? 'بوردة الكاش على $hit — حطها في cashPort'
            : 'مفيش منفذ ردّ ببايتات. شوف المنافذ اللي "ماقدرش يفتح" أو "فتح بس صامت"';
        _pushHistory('فحص الكاش: ${hit ?? 'مفيش رد'}');
      });
    });
  }

  Future<void> _listenCashPorts() async {
    await _run('cashListen', 'استماع لمنافذ الكاش', () async {
      final config = await MachineConfig.load();
      final juicePort = link.port ?? '/dev/ttyS3';
      final discovered = <String>{};
      try {
        final list = await _cashChannel.invokeMethod<dynamic>('listPorts');
        if (list is List) {
          discovered.addAll(list.map((e) => e.toString()));
        }
      } on PlatformException {
        // Ignored.
      } on MissingPluginException {
        // Ignored.
      }
      final ports = <String>{
        config.cashPort,
        ...discovered,
        '/dev/ttyS0',
        '/dev/ttyS1',
        '/dev/ttyS2',
        '/dev/ttyS4',
        '/dev/ttyUSB0',
      }.where((p) => p.isNotEmpty && p != juicePort).toList();
      const bauds = <int>[9600, 19200, 38400, 57600, 115200];

      final lines = <String>[];
      String? hit;
      for (final port in ports) {
        for (final baud in bauds) {
          final hex = await _passiveListen(port, baud);
          if (hex.isNotEmpty) {
            lines.add('$port @$baud → $hex ✅');
            hit ??= '$port @$baud';
          }
        }
      }
      if (lines.isEmpty) {
        lines.add('مفيش أي منفذ بعت بايتات لوحده على أي باودريت.');
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _actionStatus['cashListen'] = lines.join('\n');
        _banner = hit != null
            ? 'البوردة بتتكلم على $hit'
            : 'البوردة مش بتبعت حاجة لوحدها — غالبًا الكاش موصول بلوحة الماكينة مش منفذ مستقل';
        _pushHistory('استماع الكاش: ${hit ?? 'صامت'}');
      });
    });
  }

  Future<String> _passiveListen(String port, int baud) async {
    final opened = await _openCash(port, baud);
    if (opened != null) {
      return '';
    }
    try {
      await _cashChannel.invokeMethod<void>('clearRx');
      // Listen only — send nothing. A real MDB232 auto-reports 30 09 when idle.
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      final bytes = await _drainCash();
      return bytes.isEmpty
          ? ''
          : bytes.take(24).map((b) => (b & 0xFF).toRadixString(16).padLeft(2, '0')).join(' ');
    } on PlatformException {
      return '';
    } on MissingPluginException {
      return '';
    } finally {
      await _closeCash();
    }
  }

  Future<String> _probeCashPort(String port, int baud) async {
    final opened = await _openCash(port, baud);
    if (opened != null) {
      // Distinguish "cannot open" from "open but silent".
      return 'ماقدرش يفتح ($opened)';
    }
    try {
      await _cashChannel.invokeMethod<void>('clearRx');
      // MDB232 bring-up, both firmware dialects: reset, enable all bills, poll.
      await _cashWrite(<int>[0x30]);
      await _cashWrite(<int>[0x02]);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await _cashWrite(<int>[0x34, 0xFF, 0xFF, 0xFF, 0xFF]);
      await _cashWrite(<int>[0x04, 0xFF, 0xFF, 0xFF, 0xFF]);
      await _cashWrite(<int>[0x33]);
      await _cashWrite(<int>[0x01]);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final bytes = await _drainCash();
      return bytes.isEmpty
          ? 'فتح بس صامت'
          : bytes.map((b) => (b & 0xFF).toRadixString(16).padLeft(2, '0')).join(' ');
    } on PlatformException catch (e) {
      return 'فتح، خطأ قراءة (${e.message})';
    } on MissingPluginException {
      return 'مفيش بلَج-إن';
    } finally {
      await _closeCash();
    }
  }

  /// Returns null on success, else an error string.
  Future<String?> _openCash(String port, int baud) async {
    try {
      final err = await _cashChannel.invokeMethod<String>('open', <String, Object>{
        'path': port,
        'baud': baud,
        'parity': 'none',
      });
      if (err != null && err.isNotEmpty) {
        return err;
      }
      return null;
    } on PlatformException catch (e) {
      return e.message ?? 'platform';
    } on MissingPluginException {
      return 'no-plugin';
    }
  }

  Future<List<int>> _drainCash() async {
    try {
      final drained = await _cashChannel.invokeMethod<dynamic>('drain');
      if (drained is Uint8List) {
        return drained;
      }
      if (drained is List) {
        return drained.cast<int>();
      }
      return const <int>[];
    } on PlatformException {
      return const <int>[];
    } on MissingPluginException {
      return const <int>[];
    }
  }

  Future<void> _closeCash() async {
    try {
      await _cashChannel.invokeMethod<void>('close');
    } on PlatformException {
      // Ignored.
    } on MissingPluginException {
      // Ignored.
    }
  }

  Future<void> _cashWrite(List<int> data) async {
    try {
      await _cashChannel.invokeMethod<String>('write', <String, Object>{
        'data': Uint8List.fromList(data),
      });
    } on PlatformException {
      // Ignored.
    } on MissingPluginException {
      // Ignored.
    }
  }

  Future<void> _testCashArm() async {
    await _run('cashArm', 'تفعيل ماكينة الكاش', () async {
      final config = await MachineConfig.load();
      final juicePort = link.port ?? '/dev/ttyS3';
      final reader = CashReader(
        noteEgp: config.cashNoteEgp,
        protocol: config.cashProtocolEnum,
        denominations: config.cashDenoms,
        juicePort: juicePort,
      );
      final opened = await reader.open(config.cashPort, baud: config.cashBaud);
      if (!opened) {
        setState(() {
          _actionStatus['cashArm'] = 'فشل فتح منفذ الكاش';
          _banner = 'منفذ الكاش مش اتفتح — جرّب cashPort في الإعدادات';
        });
        return;
      }
      final armed = await reader.arm(amountEgp: config.priceEgp > 0 ? config.priceEgp : 25);
      final cashPort = reader.port ?? config.cashPort;
      var credited = 0;
      final sub = reader.credits.listen((total) => credited = total);
      String frameLine() {
        final frames = reader.captureFrames;
        final regs = reader.modbusRegisters;
        final tail = frames.isEmpty
            ? '—'
            : frames.sublist(frames.length > 6 ? frames.length - 6 : 0).join('\n');
        return 'إطارات البوردة:\n$tail\nسجلات=${regs.isEmpty ? '—' : regs.join(',')}';
      }

      if (mounted) {
        setState(() {
          _actionStatus['cashArm'] =
              'شغال الآن على $cashPort\n${reader.activeProtocol.name} · أوامر ${reader.commandsSent}\nحط الورقة خلال 40 ثانية\n${frameLine()}';
          _banner = 'حط الورقة دلوقتي';
        });
      }
      // Refresh the live view every 2s so a photo captures the bill frame.
      for (var t = 0; t < 20; t++) {
        await Future<void>.delayed(const Duration(seconds: 2));
        if (!mounted) {
          break;
        }
        setState(() {
          _actionStatus['cashArm'] =
              'شغال على $cashPort · ${reader.activeProtocol.name} · أوامر ${reader.commandsSent}\nالمبلغ=$credited · آخر حالة=${reader.lastStatus}\n${frameLine()}';
        });
      }
      final last = reader.lastStatus;
      await sub.cancel();
      await reader.close();
      if (!mounted) {
        return;
      }
      setState(() {
        _actionStatus['cashArm'] = armed
            ? 'اتفتح $cashPort · ${reader.activeProtocol.name} · أوامر ${reader.commandsSent}\nآخر حالة=$last · المبلغ=$credited\n${frameLine()}'
            : 'المنفذ اتفتح لكن التفعيل فشل';
        _banner = credited > 0
            ? 'تمام! البوردة قبلت $credited جنيه'
            : (armed
                ? 'ماكينة الكاش اتفعّلت على $cashPort — صوّر الإطارات وابعتها'
                : 'تفعيل الكاش فشل');
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final linkText = _actionStatus['link'] ??
        (link.machineAlive
            ? 'متصل ورادة على ${link.port}'
            : (link.connected ? 'منفذ ${link.port} مفتوح بدون رد' : 'غير متصل'));
    final linkColor = link.machineAlive
        ? const Color(0xFF067647)
        : (link.connected ? const Color(0xFFB54708) : const Color(0xFFB42318));

    final isAr = widget.lang == AppLang.ar;
    final serviceTheme = ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      scaffoldBackgroundColor: const Color(0xFFF4F6F8),
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF1F2937),
        brightness: Brightness.light,
        primary: const Color(0xFF1F2937),
        onPrimary: Colors.white,
        surface: Colors.white,
        onSurface: const Color(0xFF111827),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: const Color(0xFF1F2937),
          foregroundColor: Colors.white,
          disabledBackgroundColor: const Color(0xFFD0D5DD),
          disabledForegroundColor: const Color(0xFF344054),
          minimumSize: const Size.fromHeight(52),
          textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      inputDecorationTheme: const InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        labelStyle: TextStyle(color: Color(0xFF111827), fontWeight: FontWeight.w700, fontSize: 15),
        floatingLabelStyle: TextStyle(color: Color(0xFF111827), fontWeight: FontWeight.w700),
        border: OutlineInputBorder(borderSide: BorderSide(color: Color(0xFF98A2B3), width: 1.4)),
        enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: Color(0xFF98A2B3), width: 1.4)),
        focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: Color(0xFF1F2937), width: 2)),
      ),
    );
    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Theme(
      data: serviceTheme,
      child: Scaffold(
      backgroundColor: const Color(0xFFF4F6F8),
      appBar: AppBar(
        title: Text(isAr ? 'خدمة وتجريب الماكينة' : 'Service & diagnostics'),
        backgroundColor: const Color(0xFF111827),
        foregroundColor: Colors.white,
        actions: <Widget>[
          if (_busy)
            const Padding(
              padding: EdgeInsets.all(16),
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
              ),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border.all(color: linkColor, width: 2),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(linkText, style: TextStyle(color: linkColor, fontSize: 20, fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                Text(_banner, style: const TextStyle(fontSize: 16, color: Color(0xFF111827), fontWeight: FontWeight.w600, height: 1.35)),
                const SizedBox(height: 8),
                Text('المنفذ: ${link.port ?? '-'}', style: const TextStyle(color: Color(0xFF111827), fontSize: 15)),
                Text('آخر إرسال: ${link.lastTx.isEmpty ? '-' : link.lastTx}', style: const TextStyle(color: Color(0xFF111827), fontSize: 15)),
                Text('آخر استقبال: ${link.lastRx.isEmpty ? '-' : link.lastRx}', style: const TextStyle(color: Color(0xFF111827), fontSize: 15)),
                Text('آخر إطار: ${link.lastFrame.isEmpty ? '-' : link.lastFrame}', style: const TextStyle(color: Color(0xFF111827), fontSize: 15)),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _section(_s('settingsTitle')),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFF98A2B3), width: 1.5),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(_s('settingsLead'), style: const TextStyle(color: Color(0xFF344054), fontSize: 15, height: 1.4)),
                const SizedBox(height: 12),
                _settingField(_s('settingsPrice1'), _s('settingsPrice1Help'), _price1),
                _settingField(_s('settingsPrice2'), _s('settingsPrice2Help'), _price2),
                _settingField(_s('settingsPrice3'), _s('settingsPrice3Help'), _price3),
                _settingField(_s('settingsPhone'), _s('settingsPhoneHelp'), _supportPhone, keyboard: TextInputType.phone),
                _settingField(_s('settingsEmail'), _s('settingsEmailHelp'), _supportEmail, keyboard: TextInputType.emailAddress),
                const SizedBox(height: 4),
                Text(_s('settingsCashTitle'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: Color(0xFF111827))),
                const SizedBox(height: 6),
                Text(_s('settingsCashHelp'), style: const TextStyle(color: Color(0xFF344054), fontSize: 15, height: 1.4)),
                const SizedBox(height: 10),
                _settingMenu(
                  label: _s('settingsPort'),
                  value: _cashPort,
                  items: <String>[
                    if (!_cashPorts.contains(_cashPort)) _cashPort,
                    ..._cashPorts,
                  ],
                  onChanged: (value) => setState(() => _cashPort = value),
                ),
                if (_cashPort.contains('ttyS3'))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(_s('settingsJuiceWarning'), style: const TextStyle(color: Color(0xFFB42318), fontWeight: FontWeight.w700)),
                  ),
                _settingMenu(
                  label: _s('settingsProtocol'),
                  value: _cashProtocol,
                  items: const <String>['modbus', 'mdb232', 'ict', 'auto'],
                  itemLabel: (value) => switch (value) {
                    'mdb232' => _s('settingsProtocolMdb'),
                    'ict' => _s('settingsProtocolIct'),
                    'auto' => _s('settingsProtocolAuto'),
                    _ => _s('settingsProtocolModbus'),
                  },
                  onChanged: (value) => setState(() => _cashProtocol = value),
                ),
                _settingField(_s('settingsBaud'), '', _cashBaudField),
                _settingField(_s('settingsNote'), '', _cashNoteField),
                _settingField(_s('settingsDenoms'), _s('settingsDenomsHelp'), _cashDenomsField, keyboard: TextInputType.text),
                _bigButton(_s('settingsSave'), _busy || !_settingsReady ? null : () => _run('settings', _s('settingsSave'), _persistSettings)),
                if (_settingsNote != null) ...<Widget>[
                  const SizedBox(height: 8),
                  _note(_settingsNote!),
                ],
              ],
            ),
          ),
          const SizedBox(height: 20),
          _section(isAr ? 'وضع مجاني للتجربة' : 'Free test mode'),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            decoration: BoxDecoration(
              color: _freeMode ? const Color(0xFFFFF4D6) : Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _freeMode ? const Color(0xFFB54708) : const Color(0xFF98A2B3),
                width: 1.5,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    _freeMode
                        ? (isAr ? 'مجاني — الدفع متوقف' : 'Free — payment off')
                        : (isAr ? 'الدفع شغّال' : 'Payment on'),
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18, color: Color(0xFF111827)),
                  ),
                  subtitle: Text(
                    isAr
                        ? 'لما يتفتح، الزبون ياخد الكوب من غير كاش أو QR. لو الماكينة متوصلة، المفتاح ده يتسجل في الداشبورد كمان.'
                        : 'When on, the customer gets a cup without cash or QR. On a joined machine this switch is saved to the dashboard too.',
                    style: const TextStyle(color: Color(0xFF344054), height: 1.35),
                  ),
                  value: _freeMode,
                  onChanged: _busy ? null : _setFreeMode,
                ),
                _bigButton(
                  isAr ? 'اطلب كوب واحد للتجربة' : 'Vend one test cup',
                  _busy || !_freeMode ? null : () => _send('freeVend', 'طلب مجاني', OrangeCommands.order(1)),
                ),
                if (!_freeMode)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      isAr
                          ? 'فعّل الوضع المجاني الأول عشان زر التجربة يشتغل.'
                          : 'Turn free mode on to enable the test button.',
                      style: const TextStyle(color: Color(0xFF667085), fontSize: 14),
                    ),
                  ),
                if (_actionStatus['freeVend'] != null) ...<Widget>[
                  const SizedBox(height: 8),
                  _note(_actionStatus['freeVend']!),
                ],
              ],
            ),
          ),
          const SizedBox(height: 20),
          _section('الاتصال'),
          _bigButton('فحص كل المنافذ تلقائي', _busy ? null : _scanAllPorts),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final port in const <String>['/dev/ttyS1', '/dev/ttyS3', '/dev/ttyS4', '/dev/ttyUSB0'])
                _statusButton(
                  id: 'connect:$port',
                  label: port,
                  onPressed: _busy ? null : () => _connectPort(port),
                ),
              _statusButton(
                id: 'disconnect',
                label: 'قطع الاتصال',
                onPressed: _busy ? null : _disconnect,
              ),
            ],
          ),
          const SizedBox(height: 20),
          _section('اختبار سريع لباب الاستلام'),
          _bigButton('اختبار باب الاستلام كامل', _busy ? null : _testDoor),
          const SizedBox(height: 8),
          Text(
            'بيفعّل إعداد الباب، يشغّله ثانيتين، يقفله، بعدين يسأل الحالة.',
            style: const TextStyle(color: Color(0xFF344054), fontSize: 15, height: 1.4),
          ),
          const SizedBox(height: 20),
          _section(isAr ? 'انضمام الماكينة (SaaS)' : 'Machine SaaS join'),
          TextField(
            controller: _apiBase,
            decoration: InputDecoration(
              labelText: isAr ? 'رابط الـ API' : 'API base URL',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _machineUser,
            decoration: InputDecoration(
              labelText: isAr ? 'يوزر الماكينة' : 'Machine username',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _machinePass,
            obscureText: true,
            decoration: InputDecoration(
              labelText: isAr ? 'باسورد الماكينة' : 'Machine password',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          _bigButton(isAr ? 'انضم للسحابة' : 'Join cloud', _busy ? null : _joinCloud),
          const SizedBox(height: 8),
          _bigButton(isAr ? 'قطع السحابة' : 'Leave cloud', _busy ? null : _leaveCloud),
          if (_actionStatus['cloudJoin'] != null) ...<Widget>[
            const SizedBox(height: 8),
            _note(_actionStatus['cloudJoin']!),
          ],
          const SizedBox(height: 20),
          _section(isAr ? 'ماكينة الكاش (تفعيل السحب)' : 'Cash acceptor (arm pull-in)'),
          _bigButton(
            isAr ? 'افحص منافذ الكاش (الأول)' : 'Scan cash ports (first)',
            _busy ? null : _scanCashPorts,
          ),
          const SizedBox(height: 8),
          Text(
            isAr
                ? 'بيجرّب كل منفذ ماعدا منفذ العصير، ويقولك أنهي واحد بوردة MDB بترد عليه. لو لقى منفذ، حطه في cashPort.'
                : 'Tries every port except the juice port and shows which one the MDB board answers on.',
            style: const TextStyle(color: Color(0xFF344054), fontSize: 15, height: 1.4),
          ),
          if (_actionStatus['cashScan'] != null) ...<Widget>[
            const SizedBox(height: 8),
            _note(_actionStatus['cashScan']!),
          ],
          const SizedBox(height: 12),
          _bigButton(
            isAr ? 'استماع للبوردة (بدون إرسال)' : 'Listen only (no send)',
            _busy ? null : _listenCashPorts,
          ),
          const SizedBox(height: 8),
          Text(
            isAr
                ? 'بيسمع كل المنافذ على عدة سرعات من غير ما يبعت حاجة. بوردة MDB الحقيقية بتبعت 30 09 لوحدها. لو كله صامت يبقى الكاش موصول بلوحة الماكينة مش بمنفذ لوحده.'
                : 'Listens on all ports at several baud rates without sending. A real MDB board auto-reports 30 09.',
            style: const TextStyle(color: Color(0xFF344054), fontSize: 15, height: 1.4),
          ),
          if (_actionStatus['cashListen'] != null) ...<Widget>[
            const SizedBox(height: 8),
            _note(_actionStatus['cashListen']!),
          ],
          const SizedBox(height: 12),
          _bigButton(
            isAr ? 'فعّل ماكينة الكاش 30 ثانية' : 'Arm cash acceptor 30s',
            _busy ? null : _testCashArm,
          ),
          const SizedBox(height: 8),
          Text(
            isAr
                ? 'بيبعت أوامر Enable/MDB عشان الرولر يسحب الورق. لو الورق اتشال هنا، الدفع في الشاشة هيشتغل.'
                : 'Sends Enable/MDB so the roller pulls notes. If cash pulls here, payment screen will work.',
            style: const TextStyle(color: Color(0xFF344054), fontSize: 15, height: 1.4),
          ),
          if (_actionStatus['cashArm'] != null) ...<Widget>[
            const SizedBox(height: 8),
            _note(_actionStatus['cashArm']!),
          ],
          const SizedBox(height: 20),
          _section('استعلامات'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              _cmd('status', 'حالة عامة', OrangeCommands.queryStatus()),
              _cmd('orderStatus', 'حالة الطلب', OrangeCommands.queryOrder()),
              _cmd('temp', 'الحرارة', OrangeCommands.queryTemperature()),
              _cmd('pos', 'الموضع', OrangeCommands.queryPosition()),
              _cmd('oranges', 'برتقال/كوب', OrangeCommands.queryOrangesPerCup()),
              _cmd('warn', 'تحذيرات', OrangeCommands.queryWarnings()),
            ],
          ),
          const SizedBox(height: 20),
          _section('الطلب'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              _cmd('order1', 'اطلب كوب واحد', OrangeCommands.order(1)),
              _cmd('order2', 'اطلب كوبين', OrangeCommands.order(2)),
              _cmd('order3', 'اطلب 3 أكواب', OrangeCommands.order(3)),
              _cmd('cancel', 'إلغاء الطلب', OrangeCommands.cancelOrder()),
              _cmd('stop', 'إيقاف فوري', OrangeCommands.stopNow()),
            ],
          ),
          const SizedBox(height: 20),
          _section('تجريب المخارج — نبضة تشغيل/إيقاف'),
          Text(
            'كل زر بيشغّل الخرج ~1.8 ثانية بعدين يقفله، وبيعرض الرد الحقيقي بس.',
            style: const TextStyle(color: Color(0xFF344054), fontSize: 15, height: 1.4),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final entry in debugActions.entries)
                _statusButton(
                  id: 'pulse:${entry.key}',
                  label: entry.value,
                  onPressed: _busy ? null : () => _pulse('pulse:${entry.key}', entry.value, entry.key),
                ),
            ],
          ),
          const SizedBox(height: 20),
          _section('تجريب يدوي — تشغيل فقط'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final entry in debugActions.entries)
                _cmd('dbgOn:${entry.key}', '${entry.value} تشغيل', OrangeCommands.debug(entry.key, true)),
            ],
          ),
          const SizedBox(height: 16),
          _section('تجريب يدوي — إيقاف فقط'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final entry in debugActions.entries)
                _cmd('dbgOff:${entry.key}', '${entry.value} إيقاف', OrangeCommands.debug(entry.key, false)),
            ],
          ),
          const SizedBox(height: 20),
          _section('إعدادات سريعة'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              _cmd('pLevel', 'وضع مستوى، 8 برتقالات', OrangeCommands.setParameter(0x01, 0, 8, 0), expect: 0x03),
              _cmd('pCount', 'وضع عد، 8 برتقالات', OrangeCommands.setParameter(0x01, 1, 8, 0), expect: 0x03),
              _cmd('pLid', 'تفعيل غطاء', OrangeCommands.setParameter(0x07, 1, 0, 0), expect: 0x03),
              _cmd('pDoor', 'تفعيل باب الاستلام', OrangeCommands.setParameter(0x08, 1, 0, 0), expect: 0x03),
            ],
          ),
          const SizedBox(height: 20),
          _section('سجل الأوامر'),
          Container(
            width: double.infinity,
            constraints: const BoxConstraints(minHeight: 180),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF1F1F1F),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              _history.isEmpty ? 'لسه مفيش أوامر' : _history.join('\n'),
              style: const TextStyle(color: Colors.white, fontFamily: 'monospace', fontSize: 13, height: 1.35),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    ),
    ),
    );
  }

  static const _cashPorts = <String>['/dev/ttyS4', '/dev/ttyS0', '/dev/ttyS1', '/dev/ttyS2', '/dev/ttyUSB0'];

  Widget _settingField(String label, String help, TextEditingController controller, {TextInputType? keyboard}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: controller,
        keyboardType: keyboard ?? TextInputType.number,
        decoration: InputDecoration(
          labelText: label,
          helperText: help.isEmpty ? null : help,
          helperMaxLines: 3,
        ),
      ),
    );
  }

  Widget _settingMenu({
    required String label,
    required String value,
    required List<String> items,
    required ValueChanged<String> onChanged,
    String Function(String value)? itemLabel,
  }) {
    final unique = items.toSet().toList();
    final selected = unique.contains(value) ? value : unique.first;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: DropdownButtonFormField<String>(
        value: selected,
        decoration: InputDecoration(labelText: label),
        items: <DropdownMenuItem<String>>[
          for (final item in unique)
            DropdownMenuItem<String>(
              value: item,
              child: Text(itemLabel?.call(item) ?? item),
            ),
        ],
        onChanged: (next) {
          if (next != null) {
            onChanged(next);
          }
        },
      ),
    );
  }

  Widget _note(String text) {
    final failed = text.contains('فشل') || text.contains('rejected') || text.contains('Exception');
    final color = failed ? const Color(0xFFB42318) : const Color(0xFF067647);
    final background = failed ? const Color(0xFFFEE4E2) : const Color(0xFFE7F6EE);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color, width: 1.5),
      ),
      child: Text(
        text,
        style: TextStyle(color: color, fontSize: 16, fontWeight: FontWeight.w700, height: 1.35),
      ),
    );
  }

  Widget _section(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        title,
        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: Color(0xFF111827)),
      ),
    );
  }

  Widget _bigButton(String label, VoidCallback? onPressed) {
    return SizedBox(
      width: double.infinity,
      child: FilledButton(onPressed: onPressed, child: Text(label)),
    );
  }

  Widget _cmd(String id, String label, Uint8List frame, {int? expect}) {
    return _statusButton(
      id: id,
      label: label,
      onPressed: _busy ? null : () => _send(id, label, frame, expectCommand: expect),
    );
  }

  Widget _statusButton({
    required String id,
    required String label,
    required VoidCallback? onPressed,
  }) {
    final status = _actionStatus[id];
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 160, maxWidth: 280),
      child: Material(
        color: Colors.white,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: Color(0xFF98A2B3), width: 1.4),
        ),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(label, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: Color(0xFF111827))),
                const SizedBox(height: 6),
                Text(
                  status ?? 'جاهز',
                  style: TextStyle(color: _statusColor(status), fontSize: 14, height: 1.35, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Color _statusColor(String? status) {
    if (status == null || status == 'جاهز') {
      return const Color(0xFF667085);
    }
    if (status.startsWith('تم') || status.contains('رادة')) {
      return const Color(0xFF067647);
    }
    if (status.contains('فشل') || status.contains('مش مفتوح')) {
      return const Color(0xFFB42318);
    }
    if (status.contains('مفيش رد') || status.contains('بدون رد') || status.contains('جاري')) {
      return const Color(0xFFB54708);
    }
    return const Color(0xFF344054);
  }
}
