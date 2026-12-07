import 'dart:async';

import '../app_version.dart';
import '../machine/serial_link.dart';
import '../payment/paymob.dart';
import 'cloud_api.dart';
import 'cloud_session.dart';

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
      await api.heartbeat(
        appVersion: kioskVersion,
        serialAlive: link.machineAlive,
        cashArmed: cashArmed,
        hasFault: _fault,
        message: link.lastFrame.isEmpty ? null : link.lastFrame,
      );
    } on Exception {
      // Offline tablets should keep vending locally.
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
      supportPhone: (remote['supportPhone'] as String?) ?? local.supportPhone,
      supportEmail: (remote['supportEmail'] as String?) ?? local.supportEmail,
      apiBaseUrl: (remote['apiBaseUrl'] as String?) ?? local.apiBaseUrl,
    );
  }

  Future<void> dispose() async {
    _heartbeat?.cancel();
  }
}
