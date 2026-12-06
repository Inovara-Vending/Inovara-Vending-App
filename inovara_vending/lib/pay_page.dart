import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'machine/orange_protocol.dart';
import 'machine/serial_link.dart';
import 'payment/paymob.dart';

class PayPage extends StatefulWidget {
  const PayPage({
    super.key,
    required this.link,
    required this.cash,
    this.cups = 1,
    this.amountEgp = 0,
  });

  final SerialLink link;
  final bool cash;
  final int cups;
  final int amountEgp;

  @override
  State<PayPage> createState() => _PayPageState();
}

class _PayPageState extends State<PayPage> {
  MachineConfig? _config;
  QrPayment? _payment;
  Timer? _poll;
  String _message = 'جاري التحميل';
  bool _paid = false;
  bool _vended = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    final config = await MachineConfig.load();
    if (!mounted) {
      return;
    }
    setState(() => _config = config);
    final amount = _amount(config);
    if (widget.cash) {
      setState(() {
        _message = amount > 0
            ? 'ضع $amount جنيه في الماكينة ثم اضغط تم الدفع'
            : 'سعر الكوب غير مكتوب في الإعدادات';
      });
      return;
    }
    final missing = config.missingPaymobFields;
    if (missing.isNotEmpty) {
      setState(() => _message = 'ناقص بيانات Paymob:\n${missing.join('\n')}');
      return;
    }
    try {
      final payment = await PaymobClient(config).createQrPayment(amountCents: _amount(config) * 100);
      if (!mounted) {
        return;
      }
      setState(() {
        _payment = payment;
        _message = 'امسح الكود من موبايلك وادفع';
      });
      _poll = Timer.periodic(const Duration(seconds: 3), (_) => _check());
    } on Exception catch (error) {
      setState(() => _message = error.toString());
    }
  }

  Future<void> _check() async {
    final config = _config;
    final payment = _payment;
    if (config == null || payment == null || _paid) {
      return;
    }
    final paid = await PaymobClient(config).isPaid(payment.reference);
    if (paid && mounted) {
      _poll?.cancel();
      setState(() {
        _paid = true;
        _message = 'تم الدفع';
      });
      final navigator = Navigator.of(context);
      await _vend();
      if (mounted) {
        navigator.pop(true);
      }
    }
  }

  Future<void> _vend() async {
    if (!widget.link.connected) {
      setState(() => _message = 'تم تسجيل الدفع، لكن الماكينة غير متصلة بالمنفذ');
      return;
    }
    try {
      await widget.link.send(OrangeCommands.order(widget.cups.clamp(1, 3)));
      setState(() {
        _vended = true;
        _message = 'جاري تحضير العصير';
      });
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
    final price = '$amount جنيه';
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 72,
        leadingWidth: 140,
        leading: TextButton.icon(
          onPressed: () => Navigator.of(context).pop(false),
          icon: const Icon(Icons.arrow_back),
          label: const Text('رجوع', style: TextStyle(fontSize: 20)),
        ),
        title: Text(widget.link.connected ? 'الماكينة متصلة' : 'الماكينة غير متصلة'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: <Widget>[
          Text(price, textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineMedium),
          const SizedBox(height: 16),
          Text(_message, textAlign: TextAlign.center),
          const SizedBox(height: 24),
          if (!widget.cash && _payment != null)
            Center(
              child: QrImageView(
                data: _payment!.checkoutUrl,
                size: 260,
                backgroundColor: Colors.white,
              ),
            ),
          if (widget.cash)
            FilledButton(
              onPressed: config == null || amount <= 0 || _vended
                  ? null
                  : () async {
                      setState(() => _paid = true);
                      final navigator = Navigator.of(context);
                      await _vend();
                      if (mounted) {
                        navigator.pop(true);
                      }
                    },
              child: const Text('تم الدفع'),
            ),
          if (_paid && !_vended)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: OutlinedButton(
                onPressed: _vend,
                child: const Text('إعادة إرسال أمر الكوب'),
              ),
            ),
        ],
      ),
    );
  }
}
