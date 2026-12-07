import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'cloud/cloud_sync.dart';
import 'l10n/kiosk_text.dart';
import 'machine/orange_protocol.dart';
import 'machine/serial_link.dart';
import 'payment/cash_reader.dart';
import 'payment/paymob.dart';

/// Unified payment: cash acceptor + QR both run automatically.
/// No manual "paid" button — payment completes when cash reaches the price
/// or Paymob reports the QR intention as paid.
class PayPage extends StatefulWidget {
  const PayPage({
    super.key,
    required this.link,
    this.cups = 1,
    this.amountEgp = 0,
    this.lang = AppLang.ar,
    this.config,
    this.cloud,
  });

  final SerialLink link;
  final int cups;
  final int amountEgp;
  final AppLang lang;
  final MachineConfig? config;
  final CloudSync? cloud;

  @override
  State<PayPage> createState() => _PayPageState();
}

class _PayPageState extends State<PayPage> {
  MachineConfig? _config;
  QrPayment? _payment;
  CashReader? _cash;
  StreamSubscription<int>? _cashSub;
  StreamSubscription<String>? _cashStatusSub;
  Timer? _poll;
  Timer? _timeout;
  String _message = '';
  String _cashState = '';
  bool _paid = false;
  bool _finishing = false;
  bool _cashArmed = false;
  int _inserted = 0;
  int _secondsLeft = 120;

  KioskText get t => KioskText(widget.lang);

  @override
  void initState() {
    super.initState();
    _message = t.starting;
    _timeout = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _paid) {
        return;
      }
      setState(() => _secondsLeft -= 1);
      if (_secondsLeft <= 0) {
        _timeout?.cancel();
        Navigator.of(context).pop(false);
      }
    });
    _start();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _timeout?.cancel();
    _cashSub?.cancel();
    _cashStatusSub?.cancel();
    unawaited(_cash?.close() ?? Future<void>.value());
    super.dispose();
  }

  Future<void> _start() async {
    final config = widget.config ?? await MachineConfig.load();
    if (!mounted) {
      return;
    }
    setState(() {
      _config = config;
      _message = t.insertOrScan;
    });
    final amount = _amount(config);
    if (amount <= 0) {
      setState(() => _message = t.paymobMissing);
      return;
    }

    await _startCash(config);
    await _startQr(config, amount);
  }

  Future<void> _startCash(MachineConfig config) async {
    setState(() {
      _cashState = t.armingCash;
      _message = t.armingCash;
    });
    final juicePort = widget.link.port ?? '/dev/ttyS3';
    final reader = CashReader(
      noteEgp: config.cashNoteEgp,
      protocol: config.cashProtocolEnum,
      denominations: config.cashDenoms,
      juicePort: juicePort,
    );
    _cash = reader;
    final amount = _amount(config);
    final opened = await reader.open(
      config.cashPort,
      baud: config.cashBaud,
      fallbacks: <String>['/dev/ttyS4', '/dev/ttyS1', '/dev/ttyUSB0', '/dev/ttyS2'],
    );
    if (!mounted) {
      return;
    }
    if (!opened) {
      setState(() {
        _cashArmed = false;
        _cashState = t.cashOffline;
        _message = '${t.insertOrScan}\n${t.cashOffline}';
      });
      return;
    }

    _cashSub = reader.credits.listen((total) {
      if (!mounted || _paid) {
        return;
      }
      setState(() {
        _inserted = total;
        _message = t.waitingCash;
        _cashState = t.cashReady;
      });
      if (total >= amount) {
        _completePaid();
      }
    });
    _cashStatusSub = reader.status.listen((line) {
      if (!mounted || _paid) {
        return;
      }
      if (line.startsWith('cash_armed') || line.startsWith('cash_enabled')) {
        setState(() {
          _cashArmed = true;
          _cashState = t.cashReady;
          _message = t.cashReady;
        });
      } else if (line.startsWith('cash_accepted')) {
        setState(() => _cashState = t.waitingCash);
      }
    });

    final armed = await reader.arm(amountEgp: amount);
    widget.cloud?.cashArmed = armed;
    if (!mounted) {
      return;
    }
    setState(() {
      _cashArmed = armed;
      _cashState = armed ? t.cashReady : t.cashOffline;
      _message = armed ? t.cashReady : '${t.insertOrScan}\n${t.cashOffline}';
    });
  }

  Future<void> _startQr(MachineConfig config, int amount) async {
    final missing = config.missingPaymobFields.where((item) => item != 'سعر الكوب بالجنيه').toList();
    if (!config.paymobReady || amount <= 0) {
      if (missing.isNotEmpty && mounted) {
        setState(() {
          // Cash can still work; show QR gap quietly.
          if (_payment == null) {
            _message = t.insertOrScan;
          }
        });
      }
      return;
    }
    try {
      final payment = await PaymobClient(config).createQrPayment(amountCents: amount * 100);
      if (!mounted) {
        return;
      }
      setState(() {
        _payment = payment;
        _message = t.waitingQr;
      });
      _poll = Timer.periodic(const Duration(seconds: 2), (_) => _checkQr());
    } on Exception catch (error) {
      if (mounted) {
        setState(() => _message = '${t.insertOrScan}\n$error');
      }
    }
  }

  Future<void> _checkQr() async {
    final config = _config;
    final payment = _payment;
    if (config == null || payment == null || _paid) {
      return;
    }
    try {
      final paid = await PaymobClient(config).isPaid(payment.reference);
      if (paid && mounted) {
        await _completePaid();
      }
    } on Exception {
      // Keep polling; transient network errors are normal on tablet.
    }
  }

  Future<void> _completePaid() async {
    if (_finishing || _paid) {
      return;
    }
    _finishing = true;
    _poll?.cancel();
    _timeout?.cancel();
    await _cash?.disarm();
    widget.cloud?.cashArmed = false;
    if (!mounted) {
      return;
    }
    setState(() {
      _paid = true;
      _message = t.paid;
    });
    final method = (_inserted > 0 && (_payment == null || _inserted >= amountFromConfig))
        ? 'cash'
        : 'qr';
    final amountPaid = amountFromConfig;
    unawaited(
      widget.cloud?.reportSale(
            cups: widget.cups,
            amountEgp: amountPaid,
            method: method,
            externalReference: _payment?.reference,
          ) ??
          Future<void>.value(),
    );
    final navigator = Navigator.of(context);
    await _vend();
    if (mounted) {
      navigator.pop(true);
    }
  }

  int get amountFromConfig {
    final config = _config;
    if (config == null) {
      return widget.amountEgp;
    }
    return _amount(config);
  }

  Future<void> _vend() async {
    if (!widget.link.connected) {
      setState(() => _message = t.paySavedNoCup);
      return;
    }
    try {
      await widget.link.send(OrangeCommands.order(widget.cups.clamp(1, 3)));
      setState(() => _message = t.preparing);
    } on Exception catch (error) {
      setState(() => _message = error.toString());
    }
  }

  int _amount(MachineConfig config) {
    if (widget.amountEgp > 0) {
      return widget.amountEgp;
    }
    return config.priceForCups(widget.cups);
  }

  @override
  Widget build(BuildContext context) {
    final config = _config;
    final amount = config == null ? widget.amountEgp : _amount(config);
    final remaining = (amount - _inserted).clamp(0, amount);
    final paidVisual = _paid || _inserted >= amount;

    return Directionality(
      textDirection: widget.lang == AppLang.ar ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            Image.asset('assets/brand/background.jpg', fit: BoxFit.cover),
            Container(color: Colors.black.withValues(alpha: 0.18)),
            SafeArea(
              child: Column(
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Row(
                      children: <Widget>[
                        Material(
                          color: const Color(0xFF1B8F4A),
                          shape: const CircleBorder(),
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: () => Navigator.of(context).pop(false),
                            child: const SizedBox(
                              width: 56,
                              height: 56,
                              child: Icon(Icons.arrow_back, color: Colors.white),
                            ),
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '${_secondsLeft}s',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Text(
                        t.priceLabel(amount),
                        style: const TextStyle(
                          color: Color(0xFF7CFFB2),
                          fontSize: 40,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        decoration: BoxDecoration(
                          color: paidVisual ? const Color(0xFF067647) : const Color(0xFFFFD60A),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          paidVisual ? t.paid : t.unpaid,
                          style: TextStyle(
                            color: paidVisual ? Colors.white : const Color(0xFF3C1518),
                            fontWeight: FontWeight.w800,
                            fontSize: 16,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    t.dontLeave,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 16),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _message,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Row(
                        children: <Widget>[
                          Expanded(child: _panel(_cashPanel(amount, remaining))),
                          const SizedBox(width: 12),
                          Expanded(child: _panel(_qrPanel())),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                    child: Text(
                      t.insertOrScan,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 16),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _panel(Widget child) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(22),
        boxShadow: const <BoxShadow>[BoxShadow(color: Colors.black26, blurRadius: 12, offset: Offset(0, 4))],
      ),
      padding: const EdgeInsets.all(16),
      child: child,
    );
  }

  Widget _cashPanel(int amount, int remaining) {
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(t.cash, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: Color(0xFFE85D04))),
          const SizedBox(height: 12),
          SizedBox(
            width: 72,
            height: 72,
            child: CircularProgressIndicator(
              value: amount <= 0 ? null : (_inserted / amount).clamp(0.0, 1.0),
              strokeWidth: 7,
              color: const Color(0xFFE85D04),
              backgroundColor: const Color(0xFFFFE5CC),
            ),
          ),
          const SizedBox(height: 12),
          Text(t.inserted, style: const TextStyle(fontSize: 14, color: Color(0xFF667085))),
          Text(
            t.priceLabel(_inserted),
            style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900, color: Color(0xFFB42318)),
          ),
          const SizedBox(height: 6),
          Text('${t.remaining}: ${t.priceLabel(remaining)}', style: const TextStyle(fontSize: 15)),
          const SizedBox(height: 10),
          Icon(
            _cashArmed ? Icons.check_circle : Icons.hourglass_top,
            color: _cashArmed ? const Color(0xFF067647) : const Color(0xFFB54708),
            size: 22,
          ),
          const SizedBox(height: 6),
          Text(
            _cashState.isEmpty
                ? (_cash?.opened == true ? (_cash?.port ?? '') : t.cashOffline)
                : _cashState,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: _cashArmed ? const Color(0xFF067647) : const Color(0xFFB54708),
            ),
          ),
          if (_cash?.port != null)
            Text(
              _cash!.port!,
              style: const TextStyle(fontSize: 11, color: Color(0xFF667085)),
            ),
        ],
      ),
    );
  }

  Widget _qrPanel() {
    if (_payment == null) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          Text(t.qr, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: Color(0xFF1E6FE8))),
          const SizedBox(height: 16),
          const Icon(Icons.qr_code_2, size: 72, color: Color(0xFF98A2B3)),
          const SizedBox(height: 12),
          Text(
            t.paymobMissing,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 14, color: Color(0xFF667085)),
          ),
        ],
      );
    }
    return Column(
      children: <Widget>[
        Text(t.qr, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: Color(0xFF1E6FE8))),
        const SizedBox(height: 8),
        Expanded(
          child: Center(
            child: QrImageView(
              data: _payment!.checkoutUrl,
              size: 200,
              backgroundColor: Colors.white,
            ),
          ),
        ),
        Text(t.waitingQr, textAlign: TextAlign.center, style: const TextStyle(fontSize: 13)),
      ],
    );
  }
}
