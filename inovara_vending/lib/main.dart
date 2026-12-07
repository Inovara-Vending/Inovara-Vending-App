import 'dart:async';

import 'package:flutter/material.dart';

import 'machine/orange_protocol.dart';
import 'machine/serial_link.dart';
import 'pay_page.dart';
import 'payment/paymob.dart';
import 'service_page.dart';

void main() {
  runApp(const InovaraVendingApp());
}

const String kioskVersion = '2.0.5';

enum KioskStep { splash, sleep, ad, cups, payment, waiting, done }

class InovaraVendingApp extends StatelessWidget {
  const InovaraVendingApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Inovara Vending',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF3C1518)),
        scaffoldBackgroundColor: const Color(0xFFFFF7ED),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final SerialLink _link = SerialLink();
  StreamSubscription<OrangeFrame>? _frames;
  StreamSubscription<String>? _logs;
  Timer? _timer;
  String _status = 'جاري الاتصال بالماكينة';
  MachineConfig? _config;
  KioskStep _step = KioskStep.splash;
  int _cups = 1;
  bool _fault = false;

  @override
  void initState() {
    super.initState();
    _frames = _link.frames.listen((frame) {
      if (!mounted) {
        return;
      }
      final text = describeFrame(frame);
      final fault = _faultFrom(frame);
      setState(() {
        _status = text;
        if (fault != null) {
          _fault = fault;
        }
      });
      if (_step == KioskStep.waiting && _link.connected && text.contains('complete')) {
        _enter(KioskStep.done);
      }
    });
    _logs = _link.log.listen((_) {});
    _loadConfig();
    _connectDefault();
    _timer = Timer(const Duration(milliseconds: 1200), () => _enter(KioskStep.sleep));
  }

  Future<void> _loadConfig() async {
    final config = await MachineConfig.load();
    if (mounted) {
      setState(() => _config = config);
    }
  }

  Future<void> _connectDefault() async {
    final listed = await _link.listPorts();
    final ports = <String>{
      ...listed,
      '/dev/ttyS1',
      '/dev/ttyS3',
      '/dev/ttyS4',
    }.toList();
    String? openedWithoutReply;
    for (final port in ports) {
      try {
        final alive = await _link.openAndProbe(port);
        if (!mounted) {
          return;
        }
        if (alive) {
          setState(() {
            _status = 'الماكينة جاهزة على $port';
            _fault = false;
          });
          return;
        }
        openedWithoutReply ??= port;
      } on Exception catch (error) {
        if (mounted) {
          setState(() => _status = '$port: $error');
        }
      }
    }
    if (!mounted) {
      return;
    }
    if (openedWithoutReply != null) {
      setState(() {
        _status = 'المنفذ $openedWithoutReply مفتوح — الماكينة مش رادة';
        _fault = false;
      });
    } else if (_status.startsWith('جاري')) {
      setState(() => _status = 'مفيش منفذ اتفتح');
    }
  }

  void _enter(KioskStep step) {
    if (!mounted) {
      return;
    }
    _timer?.cancel();
    setState(() => _step = step);
    if (step == KioskStep.waiting && _link.connected) {
      _timer = Timer(const Duration(seconds: 4), () => _enter(KioskStep.done));
    } else if (step == KioskStep.done) {
      _timer = Timer(const Duration(seconds: 3), () => _enter(KioskStep.sleep));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _frames?.cancel();
    _logs?.cancel();
    _link.close();
    super.dispose();
  }

  void _openService() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => ServicePage(link: _link),
      ),
    );
  }

  Future<void> _openPay(bool cash) async {
    final config = _config;
    final amount = config?.priceForCups(_cups) ?? 0;
    final paid = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (context) => PayPage(
          link: _link,
          cash: cash,
          cups: _cups,
          amountEgp: amount,
        ),
      ),
    );
    if (paid == true && _link.connected) {
      _enter(KioskStep.waiting);
    } else if (paid == true) {
      _enter(KioskStep.done);
      setState(() => _status = 'الدفع اتسجل والماكينة غير متصلة');
    }
  }

  bool? _faultFrom(OrangeFrame frame) {
    if (frame.command == 0x02) {
      return frame.data.isNotEmpty && frame.data[0] != 0;
    }
    if (frame.command == 0x05 && frame.data.isNotEmpty) {
      return frame.data[0] == 0x02;
    }
    return null;
  }

  String get _health {
    if (!_link.connected) {
      return 'غير متصل';
    }
    if (!_link.machineAlive) {
      return 'منفذ مفتوح — بدون رد';
    }
    if (_fault) {
      return 'متصل — يوجد عطل';
    }
    return 'متصل — كل شيء تمام';
  }

  Color get _healthColor {
    if (!_link.connected) {
      return const Color(0xFFB42318);
    }
    if (!_link.machineAlive) {
      return const Color(0xFFB54708);
    }
    if (_fault) {
      return const Color(0xFFB54708);
    }
    return const Color(0xFF067647);
  }

  @override
  Widget build(BuildContext context) {
    switch (_step) {
      case KioskStep.splash:
        return _splash();
      case KioskStep.sleep:
        return _sleep();
      case KioskStep.ad:
        return _ad();
      case KioskStep.cups:
        return _cupPicker();
      case KioskStep.payment:
        return _paymentMethods();
      case KioskStep.waiting:
        return _messageScreen('جاري تحضير العصير', _status, () => _enter(KioskStep.sleep));
      case KioskStep.done:
        final connected = _link.connected;
        return _messageScreen(
          connected ? 'تم التحضير' : 'الماكينة غير متصلة',
          connected ? 'شكرا لك' : 'الدفع اتسجل والكوب لم يتعمل',
          () => _enter(KioskStep.sleep),
        );
    }
  }

  Widget _statusChip() {
    return Material(
      color: _healthColor,
      borderRadius: BorderRadius.circular(28),
      child: InkWell(
        onLongPress: _openService,
        borderRadius: BorderRadius.circular(28),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(_health, style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700)),
              Text('نسخة $kioskVersion', style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
              Text(_status, style: const TextStyle(color: Colors.white, fontSize: 14)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _backButton(VoidCallback onPressed) {
    return SizedBox(
      height: 64,
      child: FilledButton.icon(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: const Color(0xFF3C1518),
          padding: const EdgeInsets.symmetric(horizontal: 22),
        ),
        icon: const Icon(Icons.arrow_back, size: 28),
        label: const Text('رجوع', style: TextStyle(fontSize: 24)),
      ),
    );
  }

  Widget _topBar({VoidCallback? onBack}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Row(
        children: <Widget>[
          if (onBack != null) _backButton(onBack),
          if (onBack != null) const SizedBox(width: 12),
          Expanded(child: Align(alignment: Alignment.centerLeft, child: _statusChip())),
        ],
      ),
    );
  }

  Widget _page({required Widget child, VoidCallback? onBack, Color background = const Color(0xFFFFF7ED)}) {
    return Scaffold(
      backgroundColor: background,
      body: SafeArea(
        child: Column(
          children: <Widget>[
            _topBar(onBack: onBack),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }

  Widget _splash() {
    return _page(
      child: const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text('Inovara Vending', style: TextStyle(fontSize: 36, fontWeight: FontWeight.w700)),
            SizedBox(height: 12),
            Text('جاري التشغيل', style: TextStyle(fontSize: 24)),
          ],
        ),
      ),
    );
  }

  Widget _sleep() {
    return Scaffold(
      backgroundColor: const Color(0xFF2A120F),
      body: SafeArea(
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.all(16),
              child: Align(alignment: Alignment.centerLeft, child: _statusChip()),
            ),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _enter(KioskStep.ad),
                child: const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text('وضع السكون', style: TextStyle(color: Colors.white, fontSize: 42, fontWeight: FontWeight.w700)),
                      SizedBox(height: 16),
                      Text('المس الشاشة', style: TextStyle(color: Colors.white70, fontSize: 26)),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _ad() {
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final video = Container(
      color: const Color(0xFF1C1C1C),
      child: const Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          Icon(Icons.play_circle_fill, color: Colors.white, size: 72),
          SizedBox(height: 8),
          Text('فيديو الإعلان', style: TextStyle(color: Colors.white, fontSize: 24)),
        ],
      ),
    );
    final photo = Image(image: AssetImage('assets/inovara_logo.jpg'), fit: BoxFit.contain);
    return _page(
      onBack: () => _enter(KioskStep.sleep),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          children: <Widget>[
            Expanded(
              child: wide
                  ? Row(children: <Widget>[Expanded(flex: 3, child: video), const SizedBox(width: 12), Expanded(flex: 2, child: photo)])
                  : Column(children: <Widget>[Expanded(flex: 3, child: video), const SizedBox(height: 12), Expanded(flex: 2, child: photo)]),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              height: 76,
              child: FilledButton(
                onPressed: () => _enter(KioskStep.cups),
                child: const Text('اطلب الآن', style: TextStyle(fontSize: 28)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cupPicker() {
    final config = _config;
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final buttons = <Widget>[
      for (final count in <int>[1, 2, 3])
        Padding(
          padding: const EdgeInsets.all(8),
          child: SizedBox(
            height: 110,
            child: FilledButton(
              onPressed: () {
                _cups = count;
                _enter(KioskStep.payment);
              },
              child: Text(
                config == null ? '$count كوب' : '$count كوب\n${config.priceForCups(count)} جنيه',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 26),
              ),
            ),
          ),
        ),
    ];
    return _page(
      onBack: () => _enter(KioskStep.ad),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text('عدد الأكواب', style: TextStyle(fontSize: 32, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Expanded(
              child: wide
                  ? Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: buttons.map((item) => Expanded(child: item)).toList())
                  : ListView(children: buttons),
            ),
          ],
        ),
      ),
    );
  }

  Widget _paymentMethods() {
    final config = _config;
    final total = config?.priceForCups(_cups) ?? 0;
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final cash = SizedBox(
      height: 96,
      child: FilledButton(
        onPressed: () => _openPay(true),
        child: const Text('كاش', style: TextStyle(fontSize: 32)),
      ),
    );
    final qr = SizedBox(
      height: 96,
      child: FilledButton(
        onPressed: () => _openPay(false),
        child: const Text('QR', style: TextStyle(fontSize: 32)),
      ),
    );
    return _page(
      onBack: () => _enter(KioskStep.cups),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: <Widget>[
            const Text('طريقة الدفع', style: TextStyle(fontSize: 32, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text('$_cups كوب  •  $total جنيه', style: const TextStyle(fontSize: 26)),
            const Spacer(),
            if (wide)
              Row(children: <Widget>[Expanded(child: cash), const SizedBox(width: 16), Expanded(child: qr)])
            else ...<Widget>[cash, const SizedBox(height: 12), qr],
            const Spacer(),
          ],
        ),
      ),
    );
  }

  Widget _messageScreen(String title, String subtitle, VoidCallback onBack) {
    return _page(
      onBack: onBack,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(title, style: const TextStyle(fontSize: 40, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Text(subtitle, textAlign: TextAlign.center, style: const TextStyle(fontSize: 22)),
          ],
        ),
      ),
    );
  }
}
