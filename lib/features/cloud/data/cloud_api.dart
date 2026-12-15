import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'cloud_session.dart';

class CloudPayment {
  const CloudPayment({
    required this.uuid,
    required this.checkoutUrl,
    required this.status,
    required this.saleRecorded,
  });

  final String uuid;
  final String checkoutUrl;
  final String status;
  final bool saleRecorded;

  bool get paid => status == 'paid';

  factory CloudPayment.fromBody(Map<String, dynamic> body) {
    final data = body['data'] is Map
        ? Map<String, dynamic>.from(body['data'] as Map)
        : <String, dynamic>{};
    final payment = data['payment'] is Map
        ? Map<String, dynamic>.from(data['payment'] as Map)
        : data;
    return CloudPayment(
      uuid: payment['uuid']?.toString() ?? payment['id']?.toString() ?? '',
      checkoutUrl: data['checkout_url']?.toString() ?? payment['checkout_url']?.toString() ?? '',
      status: payment['payment_status']?.toString() ?? payment['status']?.toString() ?? 'pending',
      saleRecorded: payment['sale_recorded'] == true,
    );
  }
}

class CloudHttpException implements Exception {
  CloudHttpException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  bool get retryLater => statusCode == 0 || statusCode == 401 || statusCode >= 500;

  @override
  String toString() => message;
}

class CloudApi {
  CloudApi(this.session);

  final CloudSession session;

  Uri _uri(String base, String path) {
    final normalized = base.endsWith('/') ? base.substring(0, base.length - 1) : base;
    final cleanPath = path.startsWith('/') ? path : '/$path';
    return Uri.parse('$normalized$cleanPath');
  }

  Future<Map<String, dynamic>> login({
    required String apiBaseUrl,
    required String username,
    required String password,
  }) async {
    final response = await http
        .post(
          _uri(apiBaseUrl, '/login'),
          headers: const <String, String>{
            'Accept': 'application/json',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(<String, String>{
            'username': username,
            'password': password,
          }),
        )
        .timeout(const Duration(seconds: 15));
    final body = _decode(response);
    if (response.statusCode >= 400 || body['status'] != true) {
      throw Exception(body['message']?.toString() ?? 'Join failed (${response.statusCode})');
    }
    final data = body['data'] as Map<String, dynamic>;
    final machine = data['machine'] as Map<String, dynamic>? ?? <String, dynamic>{};
    final config = data['config'] as Map<String, dynamic>? ?? <String, dynamic>{};
    await session.saveJoin(
      token: data['token'] as String,
      machineUuid: machine['uuid']?.toString() ?? '',
      apiBaseUrl: apiBaseUrl,
      username: username,
      config: config,
    );
    return data;
  }

  Future<Map<String, dynamic>> heartbeat({
    required String appVersion,
    required bool serialAlive,
    required bool cashArmed,
    required bool hasFault,
    String? message,
    Map<String, Object?>? meta,
  }) async {
    if (!session.isJoined || session.apiBaseUrl == null) {
      return <String, dynamic>{};
    }
    final response = await http
        .post(
          _uri(session.apiBaseUrl!, '/heartbeat'),
          headers: _headers(),
          body: jsonEncode(<String, Object?>{
            'app_version': appVersion,
            'serial_alive': serialAlive,
            'cash_armed': cashArmed,
            'has_fault': hasFault,
            'status': hasFault ? 'fault' : 'online',
            'message': message,
            'meta': meta,
          }),
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode == 401) {
      await session.clear();
      return <String, dynamic>{};
    }
    return _decode(response);
  }

  Future<void> reportEvent({
    required String type,
    required String level,
    required String title,
    String? message,
    String? code,
    Map<String, Object?>? meta,
  }) async {
    if (!session.isJoined || session.apiBaseUrl == null) {
      throw CloudHttpException(0, 'Not joined');
    }
    final response = await http
        .post(
          _uri(session.apiBaseUrl!, '/events'),
          headers: _headers(),
          body: jsonEncode(<String, Object?>{
            'type': type,
            'level': level,
            'title': title,
            'message': message,
            'code': code,
            'meta': meta,
          }),
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode == 401) {
      await session.clear();
    }
    if (response.statusCode >= 400) {
      final body = _decode(response);
      throw CloudHttpException(
        response.statusCode,
        body['message']?.toString() ?? 'Event sync failed (${response.statusCode})',
      );
    }
  }

  Future<void> reportSale({
    required int cups,
    required int amountEgp,
    required String method,
    String? externalReference,
    String? happenedAt,
  }) async {
    if (!session.isJoined || session.apiBaseUrl == null) {
      throw CloudHttpException(0, 'Not joined');
    }
    final response = await http
        .post(
          _uri(session.apiBaseUrl!, '/sales'),
          headers: _headers(),
          body: jsonEncode(<String, Object?>{
            'cups': cups,
            'amount_egp': amountEgp,
            'method': method,
            'external_reference': externalReference,
            'happened_at': happenedAt ?? DateTime.now().toIso8601String(),
          }),
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode == 401) {
      await session.clear();
    }
    if (response.statusCode >= 400) {
      final body = _decode(response);
      throw CloudHttpException(
        response.statusCode,
        body['message']?.toString() ?? 'Sale sync failed (${response.statusCode})',
      );
    }
  }

  Future<CloudPayment> startPayment({
    required int cups,
    required int amountEgp,
  }) async {
    if (!session.isJoined || session.apiBaseUrl == null) {
      throw Exception('Not joined');
    }
    final response = await http
        .post(
          _uri(session.apiBaseUrl!, '/payments'),
          headers: _headers(),
          body: jsonEncode(<String, Object?>{
            'cups': cups,
            'amount_egp': amountEgp,
          }),
        )
        .timeout(const Duration(seconds: 20));
    final body = _decode(response);
    if (response.statusCode == 401) {
      await session.clear();
    }
    if (response.statusCode >= 400 || body['status'] != true) {
      throw Exception(body['message']?.toString() ?? 'QR checkout failed');
    }
    final payment = CloudPayment.fromBody(body);
    if (payment.checkoutUrl.isEmpty || payment.uuid.isEmpty) {
      throw Exception('QR checkout failed');
    }
    return payment;
  }

  /// Saves operator settings. Paymob secrets are not accepted on this route.
  Future<Map<String, dynamic>> updateConfig(Map<String, Object?> fields) async {
    if (!session.isJoined || session.apiBaseUrl == null) {
      throw Exception('Not joined');
    }
    final response = await http
        .put(
          _uri(session.apiBaseUrl!, '/config'),
          headers: _headers(),
          body: jsonEncode(fields),
        )
        .timeout(const Duration(seconds: 15));
    final body = _decode(response);
    if (response.statusCode == 401) {
      await session.clear();
    }
    if (response.statusCode >= 400 || body['status'] != true) {
      throw Exception(body['message']?.toString() ?? 'Save failed (${response.statusCode})');
    }
    final data = body['data'];
    if (data is Map && data['config'] is Map) {
      return Map<String, dynamic>.from(data['config'] as Map);
    }
    return <String, dynamic>{};
  }

  Future<CloudPayment> paymentStatus(String uuid) async {
    if (!session.isJoined || session.apiBaseUrl == null) {
      throw Exception('Not joined');
    }
    final response = await http
        .get(
          _uri(session.apiBaseUrl!, '/payments/$uuid'),
          headers: _headers(),
        )
        .timeout(const Duration(seconds: 15));
    final body = _decode(response);
    if (response.statusCode == 401) {
      await session.clear();
    }
    if (response.statusCode >= 400 || body['status'] != true) {
      throw Exception(body['message']?.toString() ?? 'Payment status failed');
    }
    return CloudPayment.fromBody(body);
  }

  Map<String, String> _headers() {
    return <String, String>{
      'Accept': 'application/json',
      'Content-Type': 'application/json',
      if (session.token != null) 'Authorization': 'Bearer ${session.token}',
    };
  }

  Map<String, dynamic> _decode(http.Response response) {
    if (response.body.isEmpty) {
      return <String, dynamic>{};
    }
    final decoded = jsonDecode(response.body);
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }
    return <String, dynamic>{'data': decoded};
  }
}
