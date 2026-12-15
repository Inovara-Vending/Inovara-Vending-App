import 'dart:async';

import '../../../core/config/app_version.dart';
import '../../machine/data/serial_link.dart';
import '../../payment/data/paymob.dart';
import 'cloud_api.dart';
import 'cloud_session.dart';
import 'kiosk_screen.dart';

/// Keeps the kiosk joined to Inovara SaaS via heartbeat + sale uploads.
class CloudSync {
  CloudSync({
    required this.link,
    CloudSession? session,
  }) : session = session ?? CloudSession() {
    api = CloudApi(this.session);
  }

  final SerialLink link;
  final CloudSession session;
  late final CloudApi api;
  Timer? _heartbeat;
  bool _fault = false;
  bool cashArmed = false;
  String? statusMessage;
  void Function()? onConfigApplied;
  String? _lastIssueKey;
  DateTime? _lastIssueAt;

  Future<void> start() async {
    await session.load();
    _heartbeat?.cancel();
    if (!session.isJoined) {
      return;
    }
    _heartbeat = Timer.periodic(const Duration(seconds: 45), (_) => ping());
    await ping();
  }

  void setFault(bool value) => _fault = value;

  Future<void> ping() async {
    if (!session.isJoined) {
      return;
    }
    try {
      final body = await api.heartbeat(
        appVersion: kioskVersion,
        serialAlive: link.machineAlive,
        cashArmed: cashArmed,
        hasFault: _fault,
        message: statusMessage,
        meta: <String, Object?>{
          'port': link.port,
          'machine_alive': link.machineAlive,
          'last_frame': link.lastFrame,
        },
      );
      final data = body['data'];
      if (data is Map) {
        final config = data['config'];
        if (config is Map) {
          final remote = Map<String, dynamic>.from(config);
          await session.saveRemoteConfig(remote);
          await KioskScreenStore.instance.apply(remote, apiBaseUrl: session.apiBaseUrl);
          onConfigApplied?.call();
        }
      }
    } on Exception {
      // Offline tablets should keep vending locally.
    }
  }

  Future<void> reportIssue({
    required String type,
    required String level,
    required String title,
    String? message,
    String? code,
  }) async {
    final key = '$type|$level|$code|$title|${message ?? ''}';
    final now = DateTime.now();
    if (_lastIssueKey == key && _lastIssueAt != null && now.difference(_lastIssueAt!) < const Duration(minutes: 10)) {
      return;
    }
    _lastIssueKey = key;
    _lastIssueAt = now;
    try {
      await api.reportEvent(
        type: type,
        level: level,
        title: title,
        message: message,
        code: code,
        meta: <String, Object?>{
          'port': link.port,
          'app_version': kioskVersion,
        },
      );
    } on Exception {
      // The next heartbeat still carries the latest status.
    }
  }

  Future<void> reportSale({
    required int cups,
    required int amountEgp,
    required String method,
    String? externalReference,
  }) async {
    try {
      await api.reportSale(
        cups: cups,
        amountEgp: amountEgp,
        method: method,
        externalReference: externalReference,
      );
    } on Exception {
      // Queueing can be added later; don't block vend UX.
    }
  }

  MachineConfig mergeConfig(MachineConfig local) {
    final remote = session.remoteConfig;
    if (remote.isEmpty) {
      return local;
    }
    final prices = remote['cupPrices'];
    return MachineConfig(
      priceEgp: (remote['priceEgp'] as num?)?.toInt() ?? local.priceEgp,
      cupPrices: prices is List
          ? prices.map((item) => (item as num).toInt()).toList()
          : local.cupPrices,
      secretKey: (remote['secretKey'] as String?)?.trim().isNotEmpty == true
          ? (remote['secretKey'] as String).trim()
          : local.secretKey,
      publicKey: (remote['publicKey'] as String?)?.trim().isNotEmpty == true
          ? (remote['publicKey'] as String).trim()
          : local.publicKey,
      apiKey: (remote['apiKey'] as String?)?.trim().isNotEmpty == true
          ? (remote['apiKey'] as String).trim()
          : local.apiKey,
      integrationId: (remote['integrationId'] as num?)?.toInt() ?? local.integrationId,
      currency: (remote['currency'] as String?) ?? local.currency,
      cashPort: (remote['cashPort'] as String?) ?? local.cashPort,
      cashBaud: (remote['cashBaud'] as num?)?.toInt() ?? local.cashBaud,
      cashNoteEgp: (remote['cashNoteEgp'] as num?)?.toInt() ?? local.cashNoteEgp,
      cashProtocol: (remote['cashProtocol'] as String?) ?? local.cashProtocol,
      cashDenoms: () {
        final raw = remote['cashDenoms'];
        if (raw is List && raw.isNotEmpty) {
          return raw.map((item) => (item as num).toInt()).toList();
        }
        return local.cashDenoms;
      }(),
      supportPhone: remote.containsKey('supportPhone')
          ? (remote['supportPhone']?.toString().trim() ?? '')
          : local.supportPhone,
      supportEmail: remote.containsKey('supportEmail')
          ? (remote['supportEmail']?.toString().trim() ?? '')
          : local.supportEmail,
      apiBaseUrl: (remote['apiBaseUrl'] as String?) ?? local.apiBaseUrl,
    );
  }

  Future<void> dispose() async {
    _heartbeat?.cancel();
  }
}
