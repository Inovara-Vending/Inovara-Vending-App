import 'dart:async';

import '../../../core/config/app_version.dart';
import '../../machine/data/serial_link.dart';
import '../../payment/data/paymob.dart';
import 'cloud_api.dart';
import 'cloud_session.dart';
import 'kiosk_screen.dart';
import 'local_outbox.dart';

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
    await flush();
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
      await flush();
    } on Exception {
      // Offline tablets keep the last saved config and the outbox.
    }
  }

  /// Uploads queued sales, faults, and setting edits. Stops on the first
  /// network failure so the same row is retried in order.
  Future<bool> flush() async {
    if (!session.isJoined) {
      return false;
    }
    final jobs = await LocalOutbox.pending();
    for (final job in jobs) {
      try {
        await _send(job);
        await LocalOutbox.remove(job.id);
      } on CloudHttpException catch (error) {
        if (error.retryLater) {
          return false;
        }
        await LocalOutbox.remove(job.id);
      } on Exception {
        return false;
      }
    }
    return true;
  }

  Future<void> _send(OutboxJob job) async {
    final body = job.body;
    switch (job.kind) {
      case OutboxKind.sale:
        await api.reportSale(
          cups: (body['cups'] as num?)?.toInt() ?? 1,
          amountEgp: (body['amount_egp'] as num?)?.toInt() ?? 0,
          method: body['method']?.toString() ?? 'cash',
          externalReference: body['external_reference']?.toString(),
          happenedAt: body['happened_at']?.toString(),
        );
      case OutboxKind.event:
        final meta = body['meta'];
        await api.reportEvent(
          type: body['type']?.toString() ?? 'status',
          level: body['level']?.toString() ?? 'info',
          title: body['title']?.toString() ?? 'Kiosk',
          message: body['message']?.toString(),
          code: body['code']?.toString(),
          meta: meta is Map ? Map<String, Object?>.from(meta) : null,
        );
      case OutboxKind.config:
        final saved = await api.updateConfig(body);
        if (saved.isNotEmpty) {
          await session.saveRemoteConfig(saved);
          await KioskScreenStore.instance.apply(saved, apiBaseUrl: session.apiBaseUrl);
          onConfigApplied?.call();
        }
    }
  }

  /// Remembers a settings edit and uploads it when the network is up.
  Future<bool> pushConfig(Map<String, Object?> fields) async {
    await LocalOutbox.enqueueConfig(Map<String, dynamic>.from(fields));
    return flush();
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
    await LocalOutbox.add(
      OutboxJob(
        id: 'event-$type-$code-${now.microsecondsSinceEpoch}',
        kind: OutboxKind.event,
        body: <String, dynamic>{
          'type': type,
          'level': level,
          'title': title,
          'message': message,
          'code': code,
          'meta': <String, Object?>{
            'port': link.port,
            'app_version': kioskVersion,
          },
        },
      ),
    );
    await flush();
  }

  Future<void> reportSale({
    required int cups,
    required int amountEgp,
    required String method,
    String? externalReference,
  }) async {
    final happenedAt = DateTime.now().toIso8601String();
    final reference = (externalReference != null && externalReference.isNotEmpty)
        ? externalReference
        : 'kiosk-${DateTime.now().microsecondsSinceEpoch}';
    await LocalOutbox.add(
      OutboxJob(
        id: reference,
        kind: OutboxKind.sale,
        body: <String, dynamic>{
          'cups': cups,
          'amount_egp': amountEgp,
          'method': method,
          'external_reference': reference,
          'happened_at': happenedAt,
        },
      ),
    );
    await flush();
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
