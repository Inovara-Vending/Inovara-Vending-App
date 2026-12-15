import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Sales, faults, and setting edits waiting for the API.
///
/// The tablet writes here first. A later heartbeat uploads the rows and
/// deletes each one only after the server accepts it.
class LocalOutbox {
  static const String key = 'kiosk_outbox';
  static const int maxItems = 200;

  static Future<List<OutboxJob>> pending() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null || raw.isEmpty) {
        return const <OutboxJob>[];
      }
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <OutboxJob>[];
      }
      return decoded.whereType<Map>().map(OutboxJob.fromJson).toList();
    } on Object {
      return const <OutboxJob>[];
    }
  }

  static Future<void> add(OutboxJob job) async {
    final items = await pending();
    final next = <OutboxJob>[
      for (final item in items)
        if (item.id != job.id) item,
      job,
    ];
    await _save(_trim(next));
  }

  /// One pending settings write. A newer edit replaces the older one.
  static Future<void> enqueueConfig(Map<String, dynamic> fields) async {
    final items = await pending();
    final merged = <String, dynamic>{};
    for (final item in items.where((job) => job.kind == OutboxKind.config)) {
      merged.addAll(item.body);
    }
    merged.addAll(fields);
    final next = <OutboxJob>[
      for (final item in items)
        if (item.kind != OutboxKind.config) item,
      OutboxJob(id: 'config', kind: OutboxKind.config, body: merged),
    ];
    await _save(_trim(next));
  }

  static Future<void> remove(String id) async {
    final items = await pending();
    await _save(<OutboxJob>[
      for (final item in items)
        if (item.id != id) item,
    ]);
  }

  static List<OutboxJob> _trim(List<OutboxJob> items) {
    if (items.length <= maxItems) {
      return items;
    }
    final sales = items.where((job) => job.kind == OutboxKind.sale).toList();
    final rest = items.where((job) => job.kind != OutboxKind.sale).toList();
    final room = maxItems - sales.length;
    final keptRest = room <= 0 ? const <OutboxJob>[] : rest.skip(rest.length - room).toList();
    return <OutboxJob>[...keptRest, ...sales].take(maxItems).toList();
  }

  static Future<void> _save(List<OutboxJob> items) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, jsonEncode(items.map((job) => job.toJson()).toList()));
  }
}

enum OutboxKind { sale, event, config }

class OutboxJob {
  const OutboxJob({required this.id, required this.kind, required this.body});

  final String id;
  final OutboxKind kind;
  final Map<String, dynamic> body;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'kind': kind.name,
        'body': body,
      };

  static OutboxJob fromJson(Map<dynamic, dynamic> json) {
    final kindName = json['kind']?.toString();
    final kind = OutboxKind.values.where((value) => value.name == kindName).firstOrNull ?? OutboxKind.event;
    final body = json['body'];
    return OutboxJob(
      id: json['id']?.toString() ?? '',
      kind: kind,
      body: body is Map ? Map<String, dynamic>.from(body) : <String, dynamic>{},
    );
  }
}
