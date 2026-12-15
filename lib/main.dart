import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_version.dart';
import 'cloud/cloud_sync.dart';
import 'cloud/kiosk_screen.dart';
import 'cloud/trusted_http.dart';
import 'l10n/kiosk_text.dart';
import 'machine/orange_protocol.dart';
import 'machine/serial_link.dart';
import 'pay_page.dart';
import 'payment/free_mode.dart';
import 'payment/paymob.dart';
import 'service_page.dart';

export 'app_version.dart' show kioskVersion;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await installKioskHttp();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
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
  bool _freeMode = false;

  KioskText get t => KioskText(_lang);
  KioskScreen get screen => KioskScreenStore.instance.screen;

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
      _cloud.statusMessage = text;
      if (fault != null && fault != _fault) {
        unawaited(
          _cloud.reportIssue(
            type: 'fault',
            level: fault ? 'error' : 'info',
            title: fault ? 'Machine fault' : 'Fault cleared',
            message: text,
            code: fault ? 'MACHINE_FAULT' : 'FAULT_CLEARED',
          ),
        );
      }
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
    KioskScreenStore.instance.addListener(_onScreen);
    _cloud.onConfigApplied = () {
      if (mounted) {
        unawaited(_loadConfig());
      }
    };
    _loadConfig();
    _connectDefault();
    unawaited(_cloud.start());
    _timer = Timer(const Duration(milliseconds: 1200), () => _enter(KioskStep.sleep));
  }

  Future<void> _loadConfig() async {
    final local = await MachineConfig.load();
    await _cloud.session.load();
    final config = _cloud.mergeConfig(local);
    final freeMode = await FreeModeStore.load();
    await KioskScreenStore.instance.apply(
      _cloud.session.remoteConfig,
      apiBaseUrl: _cloud.session.apiBaseUrl ?? config.apiBaseUrl,
    );
    if (mounted) {
      setState(() {
        _config = config;
        _freeMode = freeMode;
      });
    }
  }

  void _onScreen() {
    if (mounted) {
      setState(() {});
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
          final ready = _lang == AppLang.ar ? 'الماكينة جاهزة على $port' : 'Machine ready on $port';
          setState(() {
            _status = ready;
            _fault = false;
          });
          _cloud.statusMessage = ready;
          return;
        }
        openedWithoutReply ??= port;
      } on Exception catch (error) {
        if (mounted) {
          setState(() => _status = '$port: $error');
        }
        _cloud.statusMessage = '$port: $error';
      }
    }
    if (!mounted) {
      return;
    }
    if (openedWithoutReply != null) {
      final message = _lang == AppLang.ar
          ? 'المنفذ $openedWithoutReply مفتوح — الماكينة مش رادة'
          : 'Port $openedWithoutReply open — no reply';
      setState(() {
        _status = message;
        _fault = false;
      });
      _cloud.statusMessage = message;
      unawaited(
        _cloud.reportIssue(
          type: 'serial',
          level: 'warning',
          title: 'Serial port opened without reply',
          message: message,
          code: 'SERIAL_NO_REPLY',
        ),
      );
    } else {
      unawaited(
        _cloud.reportIssue(
          type: 'serial',
          level: 'error',
          title: 'Serial disconnected',
          message: _status,
          code: 'SERIAL_DISCONNECTED',
        ),
      );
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
      _timer = Timer(Duration(seconds: screen.shopIdleSeconds), () => _enter(KioskStep.sleep));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    KioskScreenStore.instance.removeListener(_onScreen);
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
    if (_freeMode) {
      await _vendFree();
      return;
    }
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

  Future<void> _vendFree() async {
    final cups = _cups.clamp(1, 3);
    if (!_link.connected) {
      setState(() => _status = t.paySavedNoCup);
      _enter(KioskStep.done);
      return;
    }
    try {
      await _link.send(OrangeCommands.order(cups));
      unawaited(_cloud.reportSale(cups: cups, amountEgp: 0, method: 'free'));
      if (!mounted) {
        return;
      }
      _enter(KioskStep.waiting);
    } on Exception catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _status = error.toString());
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

  _KioskScale get _ui => _KioskScale(MediaQuery.sizeOf(context));

  Widget _brandHeader({bool light = false}) {
    final ui = _ui;
    final color = light ? Colors.white : const Color(0xFF3C1518);
    final logo = KioskScreenStore.instance.fileFor('logo');
    return Column(
      children: <Widget>[
        if (logo != null) ...<Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Image.file(
              logo,
              key: ValueKey<String>(logo.path),
              height: ui.dp(ui.short ? 48 : 72),
              fit: BoxFit.contain,
              gaplessPlayback: true,
            ),
          ),
          SizedBox(height: ui.gap(8)),
        ],
        _scaledLine(
          screen.brandName,
          TextStyle(
            color: light ? Colors.white : screen.primary,
            fontSize: ui.dp(ui.short ? 30 : 42),
            fontWeight: FontWeight.w900,
            height: 1.05,
          ),
        ),
        _scaledLine(
          screen.brandAccent,
          TextStyle(
            color: light ? const Color(0xFF7CFFB2) : screen.ribbon,
            fontSize: ui.dp(ui.short ? 20 : 28),
            fontWeight: FontWeight.w800,
            letterSpacing: screen.brandAccent.length <= 4 ? 4 : 0,
          ),
        ),
        _scaledLine(
          screen.byline,
          TextStyle(color: color.withValues(alpha: 0.85), fontSize: ui.dp(14)),
        ),
      ],
    );
  }

  Widget _scaledLine(String text, TextStyle style) {
    return SizedBox(
      width: double.infinity,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(text, textAlign: TextAlign.center, maxLines: 1, style: style),
      ),
    );
  }

  Widget _statusChip() {
    final ui = _ui;
    return Material(
      color: _healthColor.withValues(alpha: 0.92),
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        onLongPress: _openService,
        borderRadius: BorderRadius.circular(22),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: ui.dp(12), vertical: ui.dp(8)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                _health,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Colors.white, fontSize: ui.dp(14), fontWeight: FontWeight.w700),
              ),
              Text(
                '${t.version} $kioskVersion',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Colors.white, fontSize: ui.dp(12)),
              ),
              if (_status.isNotEmpty)
                Text(
                  _status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.white70, fontSize: ui.dp(11)),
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
          padding: EdgeInsets.symmetric(horizontal: _ui.dp(14), vertical: _ui.dp(8)),
          decoration: BoxDecoration(
            color: selected ? Colors.white : Colors.white.withValues(alpha: 0.22),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: Colors.white.withValues(alpha: 0.55)),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? screen.primary : Colors.white,
              fontWeight: FontWeight.w800,
              fontSize: _ui.dp(15),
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
      color: screen.ribbon,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPressed,
        child: SizedBox(
          width: _ui.dp(52),
          height: _ui.dp(52),
          child: Icon(Icons.arrow_back, color: Colors.white, size: _ui.dp(26)),
        ),
      ),
    );
  }

  Widget _splash() {
    final ui = _ui;
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          const KioskPhoto(slot: 'background', asset: 'assets/brand/background.jpg'),
          Container(color: Colors.black.withValues(alpha: 0.25)),
          SafeArea(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: ui.dp(24)),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _brandHeader(light: true),
                  SizedBox(height: ui.gap(24)),
                  Text(
                    t.starting,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white, fontSize: ui.dp(24)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sleep() {
    final config = _config;
    final ui = _ui;
    final cta = _lang == AppLang.ar ? screen.sleepCtaAr : screen.sleepCtaEn;
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          const KioskPhoto(slot: 'sleep', asset: 'assets/brand/sleep_contact.jpg'),
          Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[
                  Colors.black.withValues(alpha: 0.15),
                  Colors.transparent,
                  Colors.black.withValues(alpha: 0.45),
                ],
              ),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(ui.dp(16), ui.dp(8), ui.dp(16), ui.dp(12)),
              child: Column(
                children: <Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Flexible(child: _statusChip()),
                      SizedBox(width: ui.dp(8)),
                      _langToggle(),
                    ],
                  ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        return SingleChildScrollView(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(minHeight: constraints.maxHeight),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: <Widget>[
                                FadeTransition(
                                  opacity: Tween<double>(begin: 0.75, end: 1).animate(_pulse),
                                  child: ScaleTransition(
                                    scale: Tween<double>(begin: 0.96, end: 1.04).animate(_pulse),
                                    child: _sleepHero(),
                                  ),
                                ),
                                SizedBox(height: ui.gap(12)),
                                Text(
                                  _lang == AppLang.ar ? screen.sleepHeadlineAr : screen.sleepHeadlineEn,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: ui.dp(ui.short ? 16 : 20),
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                SizedBox(height: ui.gap(12)),
                                if ((config?.supportPhone ?? '').isNotEmpty) ...<Widget>[
                                  _contactPill(Icons.phone, config!.supportPhone, t.phone),
                                  SizedBox(height: ui.gap(8)),
                                  _contactPill(Icons.chat, config.supportPhone, t.whatsapp),
                                  SizedBox(height: ui.gap(8)),
                                ],
                                if ((config?.supportEmail ?? '').isNotEmpty)
                                  _contactPill(Icons.email_outlined, config!.supportEmail, t.email),
                                SizedBox(height: ui.gap(16)),
                                Text(
                                  screen.freshLabel,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: ui.dp(ui.short ? 20 : 26),
                                    fontWeight: FontWeight.w800,
                                    shadows: const <Shadow>[Shadow(blurRadius: 8, color: Colors.black45)],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  SizedBox(height: ui.gap(12)),
                  _orderButton(label: cta, onPressed: () => _enter(KioskStep.shop)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _orderButton({required String label, required VoidCallback onPressed}) {
    final ui = _ui;
    return SizedBox(
      width: double.infinity,
      height: ui.short ? 56 : 72,
      child: FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: screen.buy,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: ui.dp(ui.short ? 20 : 26), fontWeight: FontWeight.w800),
        ),
      ),
    );
  }

  Widget _sleepHero() {
    final hero = KioskScreenStore.instance.fileFor('sleep_hero');
    final size = _ui.dp(_ui.short ? 72 : 96);
    if (hero != null) {
      final heroSize = _ui.dp(_ui.short ? 88 : 120);
      return Container(
        width: heroSize,
        height: heroSize,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 3),
          boxShadow: const <BoxShadow>[BoxShadow(color: Colors.black38, blurRadius: 18)],
        ),
        clipBehavior: Clip.antiAlias,
        child: Image.file(hero, key: ValueKey<String>(hero.path), fit: BoxFit.cover, gaplessPlayback: true),
      );
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: screen.primary,
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: screen.primary.withValues(alpha: 0.45),
            blurRadius: 28,
            spreadRadius: 6,
          ),
        ],
      ),
      child: Icon(Icons.chat, color: Colors.white, size: _ui.dp(_ui.short ? 34 : 48)),
    );
  }

  Widget _contactPill(IconData icon, String value, String label) {
    final ui = _ui;
    return Container(
      width: double.infinity,
      constraints: BoxConstraints(maxWidth: ui.narrow ? double.infinity : 420),
      padding: EdgeInsets.symmetric(horizontal: ui.dp(16), vertical: ui.dp(10)),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.22),
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: Colors.white.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, color: Colors.white, size: ui.dp(24)),
          SizedBox(width: ui.dp(12)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.white, fontSize: ui.dp(16), fontWeight: FontWeight.w700),
                ),
                Text(label, style: TextStyle(color: Colors.white.withValues(alpha: 0.85), fontSize: ui.dp(12))),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _shop() {
    final config = _config;
    final ui = _ui;
    final orderLabel = _freeMode
        ? (_lang == AppLang.ar ? 'تجربة مجانية' : 'Free test')
        : (_lang == AppLang.ar ? screen.chooseCupsAr : screen.chooseCupsEn);
    final imageHeight = (ui.height * (ui.short ? 0.22 : 0.28)).clamp(120.0, 300.0);
    final badge = ui.dp(ui.short ? 72 : 96);
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          const KioskPhoto(slot: 'background', asset: 'assets/brand/background.jpg'),
          SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(ui.dp(16), ui.dp(8), ui.dp(16), ui.dp(12)),
              child: Column(
                children: <Widget>[
                  if (ui.narrow)
                    Column(
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            _backCircle(() => _enter(KioskStep.sleep)),
                            SizedBox(width: ui.dp(8)),
                            Expanded(child: _statusChip()),
                          ],
                        ),
                        SizedBox(height: ui.gap(8)),
                        _brandHeader(),
                      ],
                    )
                  else
                    Row(
                      children: <Widget>[
                        _backCircle(() => _enter(KioskStep.sleep)),
                        SizedBox(width: ui.dp(12)),
                        Expanded(child: _brandHeader()),
                        SizedBox(width: ui.dp(8)),
                        Flexible(child: _statusChip()),
                      ],
                    ),
                  SizedBox(height: ui.gap(8)),
                  Expanded(
                    child: SingleChildScrollView(
                      child: Column(
                        children: <Widget>[
                          _ribbon(_lang == AppLang.ar ? screen.productTitleAr : screen.productTitleEn),
                          if (_freeMode) ...<Widget>[
                            SizedBox(height: ui.gap(8)),
                            Container(
                              width: double.infinity,
                              padding: EdgeInsets.symmetric(horizontal: ui.dp(12), vertical: ui.dp(8)),
                              decoration: BoxDecoration(
                                color: const Color(0xFFFFF4D6),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: const Color(0xFFB54708), width: 1.5),
                              ),
                              child: Text(
                                _lang == AppLang.ar
                                    ? 'وضع مجاني للتجربة — الدفع متوقف'
                                    : 'Free test mode — payment is off',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: const Color(0xFF7A2E0E),
                                  fontWeight: FontWeight.w800,
                                  fontSize: ui.dp(14),
                                ),
                              ),
                            ),
                          ],
                          SizedBox(height: ui.gap(12)),
                          SizedBox(
                            height: imageHeight,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(24),
                              child: Stack(
                                fit: StackFit.expand,
                                children: <Widget>[
                                  const KioskPhoto(slot: 'product', asset: 'assets/brand/product.jpg'),
                                  Align(
                                    alignment: AlignmentDirectional.centerEnd,
                                    child: Padding(
                                      padding: EdgeInsets.all(ui.dp(12)),
                                      child: Container(
                                        width: badge,
                                        height: badge,
                                        decoration: BoxDecoration(
                                          color: screen.priceBadge,
                                          shape: BoxShape.circle,
                                        ),
                                        alignment: Alignment.center,
                                        padding: const EdgeInsets.all(6),
                                        child: FittedBox(
                                          child: Text(
                                            _freeMode
                                                ? (_lang == AppLang.ar ? 'مجاني' : 'Free')
                                                : screen.money(_lang, config?.priceForCups(_cups) ?? 0),
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                              color: const Color(0xFF3C1518),
                                              fontWeight: FontWeight.w900,
                                              fontSize: ui.dp(16),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          SizedBox(height: ui.gap(14)),
                          _ribbon(_lang == AppLang.ar ? screen.buyTitleAr : screen.buyTitleEn),
                          SizedBox(height: ui.gap(12)),
                          Row(
                            children: <Widget>[
                              for (final count in <int>[1, 2, 3]) ...<Widget>[
                                if (count > 1) SizedBox(width: ui.dp(10)),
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
                        ],
                      ),
                    ),
                  ),
                  SizedBox(height: ui.gap(12)),
                  _orderButton(label: orderLabel, onPressed: _openPay),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cupChip(int count, {required bool selected, int? price}) {
    return Material(
      color: selected ? screen.primary : Colors.white.withValues(alpha: 0.78),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => setState(() => _cups = count),
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: _ui.dp(_ui.short ? 10 : 18), horizontal: 4),
          child: Column(
            children: <Widget>[
              Text(
                '$count',
                style: TextStyle(
                  fontSize: _ui.dp(_ui.short ? 24 : 32),
                  fontWeight: FontWeight.w900,
                  color: selected ? Colors.white : const Color(0xFF3C1518),
                ),
              ),
              Text(
                price == null ? screen.cupsText(_lang, count) : screen.money(_lang, price),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: _ui.dp(14),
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
    final ui = _ui;
    return Container(
      constraints: BoxConstraints(maxWidth: ui.width - ui.dp(32)),
      padding: EdgeInsets.symmetric(horizontal: ui.dp(20), vertical: ui.dp(8)),
      decoration: BoxDecoration(
        color: screen.ribbon,
        borderRadius: BorderRadius.circular(8),
        boxShadow: const <BoxShadow>[BoxShadow(color: Colors.black26, blurRadius: 6, offset: Offset(0, 2))],
      ),
      child: Text(
        label,
        textAlign: TextAlign.center,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: Colors.white, fontSize: ui.dp(ui.short ? 16 : 22), fontWeight: FontWeight.w800),
      ),
    );
  }

  Widget _waiting() {
    final ui = _ui;
    final bubble = (ui.shortest * 0.22).clamp(96.0, 180.0);
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          const KioskPhoto(slot: 'waiting', asset: 'assets/brand/waiting.jpg'),
          Container(color: Colors.black.withValues(alpha: 0.12)),
          SafeArea(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: ui.dp(20), vertical: ui.dp(16)),
              child: Column(
                children: <Widget>[
                  _brandHeader(light: true),
                  const Spacer(),
                  ScaleTransition(
                    scale: Tween<double>(begin: 0.95, end: 1.05).animate(_pulse),
                    child: Container(
                      width: bubble,
                      height: bubble,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white.withValues(alpha: 0.7), width: 4),
                        boxShadow: <BoxShadow>[
                          BoxShadow(color: Colors.orange.withValues(alpha: 0.45), blurRadius: 30, spreadRadius: 4),
                        ],
                      ),
                      child: Icon(Icons.local_drink, color: Colors.white, size: bubble * 0.4),
                    ),
                  ),
                  SizedBox(height: ui.gap(20)),
                  Text(
                    _lang == AppLang.ar ? screen.preparingAr : screen.preparingEn,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white, fontSize: ui.dp(ui.short ? 20 : 26), fontWeight: FontWeight.w800),
                  ),
                  SizedBox(height: ui.gap(8)),
                  Text(
                    _lang == AppLang.ar ? screen.pleaseWaitAr : screen.pleaseWaitEn,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white, fontSize: ui.dp(ui.short ? 16 : 22)),
                  ),
                  SizedBox(height: ui.gap(8)),
                  Text(
                    _lang == AppLang.ar ? screen.squeezingAr : screen.squeezingEn,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.9), fontSize: ui.dp(16)),
                  ),
                  const Spacer(flex: 2),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _done() {
    final connected = _link.connected;
    final ui = _ui;
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          const KioskPhoto(slot: 'background', asset: 'assets/brand/background.jpg'),
          Container(color: Colors.black.withValues(alpha: 0.2)),
          SafeArea(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: ui.dp(24)),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Icon(
                    connected ? Icons.check_circle : Icons.info_outline,
                    color: Colors.white,
                    size: ui.dp(ui.short ? 64 : 88),
                  ),
                  SizedBox(height: ui.gap(16)),
                  Text(
                    connected ? (_lang == AppLang.ar ? screen.doneAr : screen.doneEn) : t.machineOffline,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white, fontSize: ui.dp(ui.short ? 28 : 36), fontWeight: FontWeight.w900),
                  ),
                  SizedBox(height: ui.gap(8)),
                  Text(
                    connected ? (_lang == AppLang.ar ? screen.thankYouAr : screen.thankYouEn) : t.paySavedNoCup,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white, fontSize: ui.dp(ui.short ? 18 : 22)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _KioskScale {
  _KioskScale(this.size);

  final Size size;

  double get width => size.width;
  double get height => size.height;
  double get shortest => size.shortestSide;
  bool get short => height < 720;
  bool get narrow => width < 720;

  double dp(double value) => value * (shortest / 800).clamp(0.78, 1.15);

  double gap(double value) => short ? value * 0.6 : value;
}
