import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Tablet copy of the operator settings. Cloud config wins when the machine is joined.
class MachineSettingsStore {
  static const String key = 'machine_settings';

  static Future<Map<String, dynamic>> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null || raw.isEmpty) {
        return <String, dynamic>{};
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } on Object {
      return <String, dynamic>{};
    }
    return <String, dynamic>{};
  }

  static Future<void> save(Map<String, dynamic> settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, jsonEncode(settings));
  }
}
