import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'cloud/cloud_sync.dart';
import 'cloud/kiosk_screen.dart';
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
  bool _saleAlreadyRecorded = false;
  int _inserted = 0;
  int _secondsLeft = 180;
  String? _qrHint;

  KioskText get t => KioskText(widget.lang);
  KioskScreen get screen => KioskScreenStore.instance.screen;

  String _tx(String key, String arabic, String english) => screen.tx(widget.lang, key, arabic, english);
  String get _lead => _tx('pay_lead', 'أدخل الورق في ماكينة الكاش أو امسح رمز QR', 'Insert cash or scan the QR code');
  String get _paidLabel => _tx('pay_paid', 'تم الدفع', 'Paid');
  String get _unpaidLabel => _tx('pay_unpaid', 'غير مدفوع', 'Unpaid');
  String get _waitLabel => _tx('pay_wait', 'لا تغادر الصفحة أثناء الدفع', 'Do not leave this page during payment');
  String get _cashLabel => _tx('pay_cash', 'كاش', 'Cash');
  String get _qrLabel => _tx('pay_qr', 'QR', 'QR');
  String get _scanLabel => _tx('pay_scan', 'امسح الكود وادفع بفيزا من الموبايل', 'Scan and pay with Visa');
  String get _insertedLabel => _tx('pay_inserted', 'المبلغ المدخل', 'Inserted');
  String get _remainingLabel => _tx('pay_remaining', 'المتبقي', 'Remaining');
  String get _offlineLabel => _tx('pay_offline', 'ماكينة الكاش غير متصلة بالمنفذ', 'Cash acceptor not connected');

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
      _message = _lead;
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
        _cashState = _tx('pay_offline', 'ماكينة الكاش غير متصلة بالمنفذ', 'Cash acceptor not connected');
        _message = '${_tx('pay_lead', 'أدخل الورق في ماكينة الكاش أو امسح رمز QR', 'Insert cash or scan the QR code')}\n$_cashState';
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
        _cashState = _tx('pay_ready', 'ماكينة الكاش شغالة — أدخل الورق الآن', 'Cash acceptor ready — insert notes now');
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
          _cashState = _tx('pay_ready', 'ماكينة الكاش شغالة — أدخل الورق الآن', 'Cash acceptor ready — insert notes now');
          _message = _cashState;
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
      _cashState = armed
          ? _tx('pay_ready', 'ماكينة الكاش شغالة — أدخل الورق الآن', 'Cash acceptor ready — insert notes now')
          : _tx('pay_offline', 'ماكينة الكاش غير متصلة بالمنفذ', 'Cash acceptor not connected');
      _message = armed
          ? _cashState
          : '${_tx('pay_lead', 'أدخل الورق في ماكينة الكاش أو امسح رمز QR', 'Insert cash or scan the QR code')}\n$_cashState';
    });
    if (!armed) {
      unawaited(
        widget.cloud?.reportIssue(
              type: 'cash',
              level: 'warning',
              title: 'Cash acceptor not connected',
              message: _tx('pay_offline', 'ماكينة الكاش غير متصلة بالمنفذ', 'Cash acceptor not connected'),
              code: 'CASH_OFFLINE',
            ) ??
            Future<void>.value(),
      );
    }
  }

  Future<void> _startQr(MachineConfig config, int amount) async {
    if (amount <= 0) {
      return;
    }
    final cloud = widget.cloud;
    if (cloud != null) {
      try {
        await cloud.session.load();
      } on Object {
        // Preferences can be unavailable; a session already in memory still counts.
      }
    }
    if (cloud != null && cloud.session.isJoined) {
      try {
        final remote = await cloud.api.startPayment(cups: widget.cups, amountEgp: amount);
        if (!mounted) {
          return;
        }
        setState(() {
          _payment = QrPayment(
            checkoutUrl: remote.checkoutUrl,
            reference: remote.uuid,
            fromBackend: true,
          );
          _qrHint = null;
          _message = _scanLabel;
        });
        _poll = Timer.periodic(const Duration(seconds: 3), (_) => _checkQr());
      } on Exception catch (error) {
        final detail = error.toString().replaceFirst('Exception: ', '');
        if (mounted) {
          setState(() {
            _qrHint = detail;
            _message = _lead;
          });
        }
        unawaited(
          cloud.reportIssue(
            type: 'payment',
            level: 'error',
            title: 'QR payment failed',
            message: detail,
            code: 'QR_FAILED',
          ),
        );
      }
      return;
    }

    if (!config.paymobReady) {
      return;
    }
    try {
      final payment = await PaymobClient(config).createQrPayment(amountCents: amount * 100);
      if (!mounted) {
        return;
      }
      setState(() {
        _payment = payment;
        _qrHint = null;
        _message = _scanLabel;
      });
      _poll = Timer.periodic(const Duration(seconds: 3), (_) => _checkQr());
    } on Exception catch (error) {
      final detail = error.toString().replaceFirst('Exception: ', '');
      if (mounted) {
        setState(() {
          _qrHint = detail;
          _message = _lead;
        });
      }
      unawaited(
        widget.cloud?.reportIssue(
              type: 'payment',
              level: 'error',
              title: 'QR payment failed',
              message: detail,
              code: 'QR_FAILED',
            ) ??
            Future<void>.value(),
      );
    }
  }

  Future<void> _checkQr() async {
    final config = _config;
    final payment = _payment;
    if (config == null || payment == null || _paid) {
      return;
    }
    try {
      if (payment.fromBackend) {
        final status = await widget.cloud?.api.paymentStatus(payment.reference);
        if (status != null && status.paid && mounted) {
          _saleAlreadyRecorded = status.saleRecorded;
          await _completePaid();
        }
        return;
      }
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
      _message = _paidLabel;
    });
    final method = (_inserted > 0 && (_payment == null || _inserted >= amountFromConfig))
        ? 'cash'
        : 'qr';
    final amountPaid = amountFromConfig;
    final backendOwnsSale = method == 'qr' && _payment?.fromBackend == true && _saleAlreadyRecorded;
    if (!backendOwnsSale) {
      unawaited(
        widget.cloud?.reportSale(
              cups: widget.cups,
              amountEgp: amountPaid,
              method: method,
              externalReference: _payment?.reference,
            ) ??
            Future<void>.value(),
      );
    }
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
      unawaited(
        widget.cloud?.reportIssue(
              type: 'vend',
              level: 'error',
              title: 'Cup was not dispensed',
              message: error.toString(),
              code: 'VEND_FAILED',
            ) ??
            Future<void>.value(),
      );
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

    final size = MediaQuery.sizeOf(context);
    final short = size.height < 720;
    final narrow = size.width < 720;
    final pad = narrow ? 12.0 : 16.0;

    return Directionality(
      textDirection: widget.lang == AppLang.ar ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            const KioskPhoto(slot: 'background', asset: 'assets/brand/background.jpg'),
            Container(color: Colors.black.withValues(alpha: 0.18)),
            SafeArea(
              child: Padding(
                padding: EdgeInsets.fromLTRB(pad, 8, pad, short ? 8 : 16),
                child: Column(
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Material(
                          color: KioskScreenStore.instance.screen.ribbon,
                          shape: const CircleBorder(),
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: () => Navigator.of(context).pop(false),
                            child: SizedBox(
                              width: short ? 44 : 56,
                              height: short ? 44 : 56,
                              child: Icon(Icons.arrow_back, color: Colors.white, size: short ? 22 : 28),
                            ),
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '${_secondsLeft}s',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: short ? 18 : 22,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: short ? 6 : 12),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          Text(
                            screen.money(widget.lang, amount),
                            style: TextStyle(
                              color: screen.accent,
                              fontSize: short ? 28 : 40,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                            decoration: BoxDecoration(
                              color: paidVisual ? const Color(0xFF067647) : screen.priceBadge,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              paidVisual ? _paidLabel : _unpaidLabel,
                              style: TextStyle(
                                color: paidVisual ? Colors.white : const Color(0xFF3C1518),
                                fontWeight: FontWeight.w800,
                                fontSize: short ? 14 : 16,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(height: short ? 4 : 8),
                    Text(
                      _waitLabel,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Colors.white, fontSize: short ? 13 : 16),
                    ),
                    SizedBox(height: short ? 4 : 8),
                    Text(
                      _message,
                      textAlign: TextAlign.center,
                      maxLines: short ? 2 : 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Colors.white, fontSize: short ? 14 : 18, fontWeight: FontWeight.w600),
                    ),
                    SizedBox(height: short ? 8 : 16),
                    Expanded(
                      child: narrow
                          ? Column(
                              children: <Widget>[
                                Expanded(child: _panel(_cashPanel(amount, remaining))),
                                const SizedBox(height: 10),
                                Expanded(child: _panel(_qrPanel())),
                              ],
                            )
                          : Row(
                              children: <Widget>[
                                Expanded(child: _panel(_cashPanel(amount, remaining))),
                                const SizedBox(width: 12),
                                Expanded(child: _panel(_qrPanel())),
                              ],
                            ),
                    ),
                    Padding(
                      padding: EdgeInsets.only(top: short ? 6 : 10),
                      child: Text(
                        _lead,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Colors.white, fontSize: short ? 13 : 16),
                      ),
                    ),
                  ],
                ),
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
          Text(_cashLabel, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: screen.primary)),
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
          Text(_insertedLabel, style: const TextStyle(fontSize: 14, color: Color(0xFF667085))),
          Text(
            screen.money(widget.lang, _inserted),
            style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900, color: Color(0xFFB42318)),
          ),
          const SizedBox(height: 6),
          Text('$_remainingLabel: ${screen.money(widget.lang, remaining)}', style: const TextStyle(fontSize: 15)),
          const SizedBox(height: 10),
          Icon(
            _cashArmed ? Icons.check_circle : Icons.hourglass_top,
            color: _cashArmed ? const Color(0xFF067647) : const Color(0xFFB54708),
            size: 22,
          ),
          const SizedBox(height: 6),
          Text(
            _cashState.isEmpty
                ? (_cash?.opened == true ? (_cash?.port ?? '') : _offlineLabel)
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
              '${_cash!.activeProtocol == CashProtocol.ict ? 'ICT 8E1' : (_cash!.activeProtocol == CashProtocol.modbus ? 'MODBUS 8N1' : 'MDB 8N1')} · ${_cash!.port} · ${_cash!.commandsSent}',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Color(0xFF111827)),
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
          Text(_qrLabel, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: screen.buy)),
          const SizedBox(height: 16),
          const Icon(Icons.qr_code_2, size: 72, color: Color(0xFF98A2B3)),
          const SizedBox(height: 12),
          Text(
            _qrHint ?? t.paymobMissing,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 14, color: Color(0xFF667085)),
          ),
        ],
      );
    }
    return Column(
      children: <Widget>[
        Text(_qrLabel, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: screen.buy)),
        const SizedBox(height: 8),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final qrSize = constraints.maxWidth < constraints.maxHeight
                  ? constraints.maxWidth
                  : constraints.maxHeight;
              return Center(
                child: QrImageView(
                  data: _payment!.checkoutUrl,
                  size: qrSize.clamp(96, 280),
                  backgroundColor: Colors.white,
                ),
              );
            },
          ),
        ),
        Text(_scanLabel, textAlign: TextAlign.center, style: const TextStyle(fontSize: 13)),
      ],
    );
  }
}
