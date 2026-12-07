import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'cloud/cloud_sync.dart';
import 'l10n/kiosk_text.dart';
import 'machine/orange_protocol.dart';
import 'machine/serial_link.dart';
import 'payment/cash_reader.dart';
import 'payment/paymob.dart';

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
  bool _busy = false;
  String _banner = 'اضغط فحص المنافذ، بعدين جرب الأوامر. الحالة تحت كل زر.';

  SerialLink get link => widget.link;

  @override
  void initState() {
    super.initState();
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
    super.dispose();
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
        setState(() {
          _actionStatus[id] = 'فشل: $error';
          _banner = '$label فشل';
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
      // Keep armed briefly so technician can insert a note and see pull-in.
      await Future<void>.delayed(const Duration(seconds: 30));
      final last = reader.lastStatus;
      await sub.cancel();
      await reader.close();
      if (!mounted) {
        return;
      }
      setState(() {
        _actionStatus['cashArm'] = armed
            ? 'اتفتح $cashPort\nتفعيل=$armed\nآخر حالة=$last\nالمبلغ أثناء الاختبار=$credited'
            : 'المنفذ اتفتح لكن التفعيل فشل';
        _banner = armed
            ? 'ماكينة الكاش اتفعّلت على $cashPort — جرب تدخل ورقة'
            : 'تفعيل الكاش فشل';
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
    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
      appBar: AppBar(
        title: Text(isAr ? 'خدمة وتجريب الماكينة' : 'Service & diagnostics'),
        backgroundColor: const Color(0xFFE85D04),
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
              color: linkColor.withValues(alpha: 0.12),
              border: Border.all(color: linkColor),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(linkText, style: TextStyle(color: linkColor, fontSize: 20, fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                Text(_banner, style: const TextStyle(fontSize: 16)),
                const SizedBox(height: 8),
                Text('المنفذ: ${link.port ?? '-'}'),
                Text('آخر إرسال: ${link.lastTx.isEmpty ? '-' : link.lastTx}'),
                Text('آخر استقبال: ${link.lastRx.isEmpty ? '-' : link.lastRx}'),
                Text('آخر إطار: ${link.lastFrame.isEmpty ? '-' : link.lastFrame}'),
              ],
            ),
          ),
          const SizedBox(height: 16),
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
            style: const TextStyle(color: Color(0xFF667085)),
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
            Text(_actionStatus['cloudJoin']!, style: const TextStyle(color: Color(0xFF067647))),
          ],
          const SizedBox(height: 20),
          _section(isAr ? 'ماكينة الكاش (تفعيل السحب)' : 'Cash acceptor (arm pull-in)'),
          _bigButton(
            isAr ? 'فعّل ماكينة الكاش 30 ثانية' : 'Arm cash acceptor 30s',
            _busy ? null : _testCashArm,
          ),
          const SizedBox(height: 8),
          Text(
            isAr
                ? 'بيبعت أوامر Enable/MDB عشان الرولر يسحب الورق. لو الورق اتشال هنا، الدفع في الشاشة هيشتغل.'
                : 'Sends Enable/MDB so the roller pulls notes. If cash pulls here, payment screen will work.',
            style: const TextStyle(color: Color(0xFF667085)),
          ),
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
            style: const TextStyle(color: Color(0xFF667085)),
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
    );
  }

  Widget _section(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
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
        elevation: 1,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                const SizedBox(height: 6),
                Text(
                  status ?? 'جاهز',
                  style: TextStyle(color: _statusColor(status), fontSize: 12, height: 1.3),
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
