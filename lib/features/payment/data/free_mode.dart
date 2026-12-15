import 'package:shared_preferences/shared_preferences.dart';

/// Test switch. When on, the shop skips cash and QR and vends immediately.
/// A joined machine also stores this on the server, and the next heartbeat applies it.
class FreeModeStore {
  static const String key = 'kiosk_free_mode';

  static Future<bool> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(key) ?? false;
    } on Object {
      return false;
    }
  }

  static Future<void> save(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(key, enabled);
  }
}
