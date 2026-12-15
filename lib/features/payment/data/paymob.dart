import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'machine_settings.dart';

import 'cash_reader.dart';

class MachineConfig {
  const MachineConfig({
    required this.priceEgp,
    required this.secretKey,
    required this.publicKey,
    required this.apiKey,
    required this.integrationId,
    required this.currency,
    this.cupPrices = const <int>[],
    this.cashPort = '/dev/ttyS4',
    this.cashBaud = 9600,
    this.cashNoteEgp = 50,
    this.cashProtocol = 'modbus',
    this.cashDenoms = const <int>[5, 10, 20, 50, 100, 200],
    this.supportPhone = '01116392600',
    this.supportEmail = 'support@inovara.net',
    this.apiBaseUrl = 'https://vending-api.inovara.net/api/v1/device',
  });

  final int priceEgp;
  final List<int> cupPrices;
  final String cashPort;
  final int cashBaud;
  final int cashNoteEgp;
  final String cashProtocol;
  final List<int> cashDenoms;
  final String supportPhone;
  final String supportEmail;
  final String apiBaseUrl;

  CashProtocol get cashProtocolEnum {
    switch (cashProtocol.toLowerCase()) {
      case 'ict':
        return CashProtocol.ict;
      case 'mdb232':
      case 'mdb':
        return CashProtocol.mdb232;
      case 'modbus':
      case 'auto':
      case '':
        return CashProtocol.modbus;
      default:
        return CashProtocol.modbus;
    }
  }

  int priceForCups(int cups) {
    if (cups >= 1 && cups <= cupPrices.length && cupPrices[cups - 1] > 0) {
      return cupPrices[cups - 1];
    }
    return priceEgp * cups;
  }
  final String secretKey;
  final String publicKey;
  final String apiKey;
  final int integrationId;
  final String currency;

  bool get paymobReady =>
      secretKey.isNotEmpty && publicKey.isNotEmpty && apiKey.isNotEmpty && integrationId > 0;

  List<String> get missingPaymobFields {
    final missing = <String>[];
    if (secretKey.isEmpty) {
      missing.add('Secret Key');
    }
    if (publicKey.isEmpty) {
      missing.add('Public Key');
    }
    if (apiKey.isEmpty) {
      missing.add('API Key');
    }
    if (integrationId <= 0) {
      missing.add('Integration ID الخاص بالـ QR');
    }
    if (priceEgp <= 0) {
      missing.add('سعر الكوب بالجنيه');
    }
    return missing;
  }

  static Future<MachineConfig> load() async {
    final raw = await rootBundle.loadString('assets/machine_config.json');
    final json = jsonDecode(raw) as Map<String, dynamic>;
    final saved = await MachineSettingsStore.load();
    for (final entry in saved.entries) {
      if (entry.value != null) {
        json[entry.key] = entry.value;
      }
    }
    final prices = json['cupPrices'];
    return MachineConfig(
      priceEgp: (json['priceEgp'] as num?)?.toInt() ?? 0,
      cupPrices: prices is List ? prices.map((item) => (item as num).toInt()).toList() : const <int>[],
      secretKey: (json['secretKey'] as String?)?.trim() ?? '',
      publicKey: (json['publicKey'] as String?)?.trim() ?? '',
      apiKey: (json['apiKey'] as String?)?.trim() ?? '',
      integrationId: (json['integrationId'] as num?)?.toInt() ?? 0,
      currency: (json['currency'] as String?)?.trim().isNotEmpty == true
          ? (json['currency'] as String).trim()
          : 'EGP',
      cashPort: (json['cashPort'] as String?)?.trim().isNotEmpty == true
          ? (json['cashPort'] as String).trim()
          : '/dev/ttyS4',
      cashBaud: (json['cashBaud'] as num?)?.toInt() ?? 9600,
      cashNoteEgp: (json['cashNoteEgp'] as num?)?.toInt() ?? 50,
      cashProtocol: (json['cashProtocol'] as String?)?.trim().isNotEmpty == true
          ? (json['cashProtocol'] as String).trim()
          : 'auto',
      cashDenoms: () {
        final raw = json['cashDenoms'];
        if (raw is List && raw.isNotEmpty) {
          return raw.map((item) => (item as num).toInt()).toList();
        }
        return const <int>[5, 10, 20, 50, 100, 200];
      }(),
      supportPhone: json.containsKey('supportPhone')
          ? (json['supportPhone']?.toString().trim() ?? '')
          : '01116392600',
      supportEmail: json.containsKey('supportEmail')
          ? (json['supportEmail']?.toString().trim() ?? '')
          : 'support@inovara.net',
      apiBaseUrl: (json['apiBaseUrl'] as String?)?.trim().isNotEmpty == true
          ? (json['apiBaseUrl'] as String).trim()
          : 'https://vending-api.inovara.net/api/v1/device',
    );
  }
}

class QrPayment {
  const QrPayment({
    required this.checkoutUrl,
    required this.reference,
    this.fromBackend = false,
  });

  final String checkoutUrl;
  final String reference;
  final bool fromBackend;
}

String paymobCheckoutUrl({required String publicKey, required String clientSecret}) {
  return 'https://eg.checkout.paymob.com/?publicKey=${Uri.encodeQueryComponent(publicKey)}&clientSecret=${Uri.encodeQueryComponent(clientSecret)}';
}

typedef PaymobPost = Future<Map<String, dynamic>> Function(
  Uri url,
  Map<String, String> headers,
  Map<String, dynamic> body,
);

class PaymobClient {
  PaymobClient(this.config, {PaymobPost? post}) : _post = post ?? defaultPaymobPost;

  final MachineConfig config;
  final PaymobPost _post;

  Future<QrPayment> createQrPayment({required int amountCents}) async {
    final reference = 'inovara-${DateTime.now().millisecondsSinceEpoch}';
    final response = await _post(
      Uri.parse('https://accept.paymob.com/v1/intention/'),
      <String, String>{
        'Authorization': 'Token ${config.secretKey}',
        'Content-Type': 'application/json',
      },
      <String, dynamic>{
        'amount': amountCents,
        'currency': config.currency,
        'payment_methods': <int>[config.integrationId],
        'items': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'Orange juice',
            'amount': amountCents,
            'description': '1 cup',
            'quantity': 1,
          },
        ],
        'billing_data': <String, String>{
          'apartment': 'NA',
          'first_name': 'Inovara',
          'last_name': 'Vending',
          'street': 'NA',
          'building': 'NA',
          'phone_number': '+201000000000',
          'city': 'Cairo',
          'country': 'EGY',
          'email': 'vending@inovara.local',
          'floor': 'NA',
          'state': 'Cairo',
        },
        'special_reference': reference,
        'expiration': 180,
      },
    );
    final clientSecret = response['client_secret'];
    if (clientSecret is! String || clientSecret.isEmpty) {
      throw PaymobException('Paymob لم يرجع client_secret');
    }
    return QrPayment(
      checkoutUrl: paymobCheckoutUrl(publicKey: config.publicKey, clientSecret: clientSecret),
      reference: reference,
    );
  }

  Future<bool> isPaid(String reference) async {
    final auth = await _post(
      Uri.parse('https://accept.paymob.com/api/auth/tokens'),
      const <String, String>{'Content-Type': 'application/json'},
      <String, dynamic>{'api_key': config.apiKey},
    );
    final token = auth['token'];
    if (token is! String || token.isEmpty) {
      return false;
    }
    try {
      final inquiry = await _post(
        Uri.parse('https://accept.paymob.com/api/ecommerce/orders/transaction_inquiry'),
        const <String, String>{'Content-Type': 'application/json'},
        <String, dynamic>{
          'auth_token': token,
          'merchant_order_id': reference,
        },
      );
      return inquiry['success'] == true && inquiry['pending'] != true;
    } on PaymobException {
      return false;
    }
  }
}

class PaymobException implements Exception {
  PaymobException(this.message);
  final String message;

  @override
  String toString() => message;
}

Future<Map<String, dynamic>> defaultPaymobPost(
  Uri url,
  Map<String, String> headers,
  Map<String, dynamic> body,
) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(url);
    request.headers.contentType = ContentType.json;
    headers.forEach((key, value) {
      if (key.toLowerCase() == 'content-type') {
        return;
      }
      request.headers.set(key, value);
    });
    request.add(utf8.encode(jsonEncode(body)));
    final response = await request.close().timeout(const Duration(seconds: 25));
    final text = await response.transform(utf8.decoder).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw PaymobException('Paymob ${response.statusCode}: $text');
    }
    final decoded = jsonDecode(text);
    if (decoded is! Map<String, dynamic>) {
      throw PaymobException('رد Paymob غير مفهوم');
    }
    return decoded;
  } finally {
    client.close(force: true);
  }
}
