import 'package:shared_preferences/shared_preferences.dart';

/// Local test switch. When on, the shop skips cash and QR and vends immediately.
/// Stored on the tablet so it survives restarts and is not overwritten by cloud config.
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
