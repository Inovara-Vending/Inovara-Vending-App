import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_version.dart';
import 'cloud/cloud_sync.dart';
import 'l10n/kiosk_text.dart';
import 'machine/orange_protocol.dart';
import 'machine/serial_link.dart';
import 'pay_page.dart';
import 'payment/paymob.dart';
import 'service_page.dart';

export 'app_version.dart' show kioskVersion;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const InovaraVendingApp());
}

enum KioskStep { splash, sleep, shop, payment, waiting, done }

class InovaraVendingApp extends StatelessWidget {
  const InovaraVendingApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Inovara Vending',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFE85D04),
          brightness: Brightness.light,
        ),
        scaffoldBackgroundColor: const Color(0xFFFF6B00),
        useMaterial3: true,
        fontFamily: 'Roboto',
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

class _HomePageState extends State<HomePage> with SingleTickerProviderStateMixin {
  final SerialLink _link = SerialLink();
  late final CloudSync _cloud = CloudSync(link: _link);
  StreamSubscription<OrangeFrame>? _frames;
  StreamSubscription<String>? _logs;
  Timer? _timer;
  late final AnimationController _pulse;
  String _status = '';
  MachineConfig? _config;
  KioskStep _step = KioskStep.splash;
  AppLang _lang = AppLang.ar;
  int _cups = 1;
  bool _fault = false;

  KioskText get t => KioskText(_lang);

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))
      ..repeat(reverse: true);
    _status = KioskText(AppLang.ar).starting;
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
          _cloud.setFault(fault);
        }
      });
      if (_step == KioskStep.waiting && _link.connected && text.contains('complete')) {
        _enter(KioskStep.done);
      }
    });
    _logs = _link.log.listen((_) {});
    _loadConfig();
    _connectDefault();
    unawaited(_cloud.start());
    _timer = Timer(const Duration(milliseconds: 1200), () => _enter(KioskStep.sleep));
  }

  Future<void> _loadConfig() async {
    final local = await MachineConfig.load();
    await _cloud.session.load();
    final config = _cloud.mergeConfig(local);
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
            _status = _lang == AppLang.ar ? 'الماكينة جاهزة على $port' : 'Machine ready on $port';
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
        _status = _lang == AppLang.ar
            ? 'المنفذ $openedWithoutReply مفتوح — الماكينة مش رادة'
            : 'Port $openedWithoutReply open — no reply';
        _fault = false;
      });
    }
  }

  void _enter(KioskStep step) {
    if (!mounted) {
      return;
    }
    _timer?.cancel();
    setState(() => _step = step);
    if (step == KioskStep.waiting && _link.connected) {
      _timer = Timer(const Duration(seconds: 45), () => _enter(KioskStep.done));
    } else if (step == KioskStep.done) {
      _timer = Timer(const Duration(seconds: 4), () => _enter(KioskStep.sleep));
    } else if (step == KioskStep.shop) {
      _timer = Timer(const Duration(seconds: 90), () => _enter(KioskStep.sleep));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _frames?.cancel();
    _logs?.cancel();
    _pulse.dispose();
    unawaited(_cloud.dispose());
    _link.close();
    super.dispose();
  }

  void _openService() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => ServicePage(link: _link, lang: _lang, cloud: _cloud),
      ),
    ).then((_) => _loadConfig());
  }

  Future<void> _openPay() async {
    final config = _config;
    final amount = config?.priceForCups(_cups) ?? 0;
    final paid = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (context) => PayPage(
          link: _link,
          cups: _cups,
          amountEgp: amount,
          lang: _lang,
          config: config,
          cloud: _cloud,
        ),
      ),
    );
    if (!mounted) {
      return;
    }
    if (paid == true && _link.connected) {
      _enter(KioskStep.waiting);
    } else if (paid == true) {
      _enter(KioskStep.done);
      setState(() => _status = t.paySavedNoCup);
    } else {
      _enter(KioskStep.shop);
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
      return t.disconnected;
    }
    if (!_link.machineAlive) {
      return t.portOpenNoReply;
    }
    if (_fault) {
      return t.connectedFault;
    }
    return t.connectedOk;
  }

  Color get _healthColor {
    if (!_link.connected) {
      return const Color(0xFFB42318);
    }
    if (!_link.machineAlive || _fault) {
      return const Color(0xFFB54708);
    }
    return const Color(0xFF067647);
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: _lang == AppLang.ar ? TextDirection.rtl : TextDirection.ltr,
      child: switch (_step) {
        KioskStep.splash => _splash(),
        KioskStep.sleep => _sleep(),
        KioskStep.shop => _shop(),
        KioskStep.payment => _shop(),
        KioskStep.waiting => _waiting(),
        KioskStep.done => _done(),
      },
    );
  }

  Widget _brandHeader({bool light = false}) {
    final color = light ? Colors.white : const Color(0xFF3C1518);
    return Column(
      children: <Widget>[
        Text(
          t.brand,
          style: TextStyle(
            color: light ? Colors.white : const Color(0xFFC1121F),
            fontSize: 42,
            fontWeight: FontWeight.w900,
            height: 1.05,
            letterSpacing: 0.5,
          ),
        ),
        Text(
          'GO',
          style: TextStyle(
            color: light ? const Color(0xFF7CFFB2) : const Color(0xFF1B8F4A),
            fontSize: 28,
            fontWeight: FontWeight.w800,
            letterSpacing: 4,
          ),
        ),
        Text(t.byInovara, style: TextStyle(color: color.withValues(alpha: 0.85), fontSize: 14)),
      ],
    );
  }

  Widget _statusChip() {
    return Material(
      color: _healthColor.withValues(alpha: 0.92),
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        onLongPress: _openService,
        borderRadius: BorderRadius.circular(22),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(_health, style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
              Text('${t.version} $kioskVersion', style: const TextStyle(color: Colors.white, fontSize: 13)),
              if (_status.isNotEmpty)
                Text(
                  _status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white70, fontSize: 11),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _langToggle() {
    Widget chip(AppLang value, String label) {
      final selected = _lang == value;
      return GestureDetector(
        onTap: () => setState(() => _lang = value),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: selected ? Colors.white : Colors.white.withValues(alpha: 0.22),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: Colors.white.withValues(alpha: 0.55)),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? const Color(0xFFE85D04) : Colors.white,
              fontWeight: FontWeight.w800,
              fontSize: 16,
            ),
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        chip(AppLang.en, t.english),
        const SizedBox(width: 8),
        chip(AppLang.ar, t.arabic),
      ],
    );
  }

  Widget _backCircle(VoidCallback onPressed) {
    return Material(
      color: const Color(0xFF1B8F4A),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPressed,
        child: const SizedBox(
          width: 56,
          height: 56,
          child: Icon(Icons.arrow_back, color: Colors.white, size: 28),
        ),
      ),
    );
  }

  Widget _splash() {
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          Image.asset('assets/brand/background.jpg', fit: BoxFit.cover),
          Container(color: Colors.black.withValues(alpha: 0.25)),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _brandHeader(light: true),
                const SizedBox(height: 24),
                Text(t.starting, style: const TextStyle(color: Colors.white, fontSize: 24)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _sleep() {
    final config = _config;
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          Image.asset('assets/brand/sleep_contact.jpg', fit: BoxFit.cover),
          Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[
                  Colors.black.withValues(alpha: 0.15),
                  Colors.transparent,
                  Colors.black.withValues(alpha: 0.35),
                ],
              ),
            ),
          ),
          SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                return SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: constraints.maxHeight - 28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            _statusChip(),
                            const Spacer(),
                            _langToggle(),
                          ],
                        ),
                        SizedBox(height: constraints.maxHeight > 700 ? 48 : 20),
                        FadeTransition(
                          opacity: Tween<double>(begin: 0.75, end: 1).animate(_pulse),
                          child: ScaleTransition(
                            scale: Tween<double>(begin: 0.96, end: 1.04).animate(_pulse),
                            child: Container(
                              width: 96,
                              height: 96,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: const Color(0xFF25D366),
                                boxShadow: <BoxShadow>[
                                  BoxShadow(
                                    color: const Color(0xFF25D366).withValues(alpha: 0.45),
                                    blurRadius: 28,
                                    spreadRadius: 6,
                                  ),
                                ],
                              ),
                              child: const Icon(Icons.chat, color: Colors.white, size: 48),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          t.alwaysWithYou,
                          style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 14),
                        _contactPill(Icons.phone, config?.supportPhone ?? '01116392600', t.phone),
                        const SizedBox(height: 8),
                        _contactPill(Icons.chat, config?.supportPhone ?? '01116392600', t.whatsapp),
                        const SizedBox(height: 8),
                        _contactPill(Icons.email_outlined, config?.supportEmail ?? 'support@inovara.net', t.email),
                        const SizedBox(height: 24),
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                t.fresh,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 26,
                                  fontWeight: FontWeight.w800,
                                  shadows: <Shadow>[Shadow(blurRadius: 8, color: Colors.black45)],
                                ),
                              ),
                            ),
                            ScaleTransition(
                              scale: Tween<double>(begin: 0.98, end: 1.03).animate(_pulse),
                              child: FilledButton(
                                onPressed: () => _enter(KioskStep.shop),
                                style: FilledButton.styleFrom(
                                  backgroundColor: const Color(0xFF1E6FE8),
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                                ),
                                child: Text(t.pressToBuy, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _contactPill(IconData icon, String value, String label) {
    return Container(
      width: 320,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.22),
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: Colors.white.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, color: Colors.white, size: 26),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(value, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700)),
                Text(label, style: TextStyle(color: Colors.white.withValues(alpha: 0.85), fontSize: 13)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _shop() {
    final config = _config;
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          Image.asset('assets/brand/background.jpg', fit: BoxFit.cover),
          SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final tall = constraints.maxHeight >= 700;
                return SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: constraints.maxHeight - 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            _backCircle(() => _enter(KioskStep.sleep)),
                            const SizedBox(width: 12),
                            Expanded(child: _brandHeader()),
                            _statusChip(),
                          ],
                        ),
                        const SizedBox(height: 8),
                        _ribbon(t.juice),
                        const SizedBox(height: 12),
                        SizedBox(
                          height: tall ? 280 : 180,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(24),
                            child: Stack(
                              fit: StackFit.expand,
                              children: <Widget>[
                                Image.asset('assets/brand/product.jpg', fit: BoxFit.cover),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: Padding(
                                    padding: const EdgeInsets.all(16),
                                    child: Container(
                                      width: 96,
                                      height: 96,
                                      decoration: const BoxDecoration(
                                        color: Color(0xFFFFD60A),
                                        shape: BoxShape.circle,
                                      ),
                                      alignment: Alignment.center,
                                      child: Text(
                                        t.priceLabel(config?.priceForCups(_cups) ?? 0),
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                          color: Color(0xFF3C1518),
                                          fontWeight: FontWeight.w900,
                                          fontSize: 16,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        _ribbon(t.buy),
                        const SizedBox(height: 12),
                        Row(
                          children: <Widget>[
                            for (final count in <int>[1, 2, 3]) ...<Widget>[
                              if (count > 1) const SizedBox(width: 10),
                              Expanded(
                                child: _cupChip(
                                  count,
                                  selected: _cups == count,
                                  price: config?.priceForCups(count),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 18),
                        SizedBox(
                          width: double.infinity,
                          height: 72,
                          child: FilledButton(
                            onPressed: _openPay,
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF1E6FE8),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                            ),
                            child: Text(
                              t.chooseCups,
                              style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _cupChip(int count, {required bool selected, int? price}) {
    return Material(
      color: selected ? const Color(0xFFE85D04) : Colors.white.withValues(alpha: 0.78),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => setState(() => _cups = count),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 18),
          child: Column(
            children: <Widget>[
              Text(
                '$count',
                style: TextStyle(
                  fontSize: 32,
                  fontWeight: FontWeight.w900,
                  color: selected ? Colors.white : const Color(0xFF3C1518),
                ),
              ),
              Text(
                price == null ? t.cupsLabel(count) : t.priceLabel(price),
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: selected ? Colors.white : const Color(0xFF3C1518),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _ribbon(String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFF1B8F4A),
        borderRadius: BorderRadius.circular(8),
        boxShadow: const <BoxShadow>[BoxShadow(color: Colors.black26, blurRadius: 6, offset: Offset(0, 2))],
      ),
      child: Text(label, style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w800)),
    );
  }

  Widget _waiting() {
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          Image.asset('assets/brand/waiting.jpg', fit: BoxFit.cover),
          Container(color: Colors.black.withValues(alpha: 0.12)),
          SafeArea(
            child: Column(
              children: <Widget>[
                const SizedBox(height: 24),
                _brandHeader(light: true),
                const Spacer(),
                ScaleTransition(
                  scale: Tween<double>(begin: 0.95, end: 1.05).animate(_pulse),
                  child: Container(
                    width: 180,
                    height: 180,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white.withValues(alpha: 0.7), width: 4),
                      boxShadow: <BoxShadow>[
                        BoxShadow(color: Colors.orange.withValues(alpha: 0.45), blurRadius: 30, spreadRadius: 4),
                      ],
                    ),
                    child: const Icon(Icons.local_drink, color: Colors.white, size: 72),
                  ),
                ),
                const SizedBox(height: 28),
                Text(
                  t.preparing,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 10),
                Text(t.pleaseWait, style: const TextStyle(color: Colors.white, fontSize: 22)),
                const SizedBox(height: 8),
                Text(
                  t.squeezing,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.9), fontSize: 16),
                ),
                const Spacer(flex: 2),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _done() {
    final connected = _link.connected;
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          Image.asset('assets/brand/background.jpg', fit: BoxFit.cover),
          Container(color: Colors.black.withValues(alpha: 0.2)),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  connected ? Icons.check_circle : Icons.info_outline,
                  color: Colors.white,
                  size: 88,
                ),
                const SizedBox(height: 16),
                Text(
                  connected ? t.done : t.machineOffline,
                  style: const TextStyle(color: Colors.white, fontSize: 36, fontWeight: FontWeight.w900),
                ),
                const SizedBox(height: 8),
                Text(
                  connected ? t.thankYou : t.paySavedNoCup,
                  style: const TextStyle(color: Colors.white, fontSize: 22),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
