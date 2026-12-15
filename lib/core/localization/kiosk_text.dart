import 'dart:convert';

import 'package:flutter/services.dart';

enum AppLang { ar, en }

/// Loads [assets/l10n/ar.json] and [assets/l10n/en.json] once at startup.
class KioskStrings {
  static const _paths = <AppLang, String>{
    AppLang.ar: 'assets/l10n/ar.json',
    AppLang.en: 'assets/l10n/en.json',
  };

  static final Map<AppLang, Map<String, String>> _tables = <AppLang, Map<String, String>>{};

  static bool get isLoaded => _tables.length == _paths.length;

  static Future<void> load() async {
    if (isLoaded) {
      return;
    }
    for (final entry in _paths.entries) {
      final raw = await rootBundle.loadString(entry.value);
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      _tables[entry.key] = decoded.map((key, value) => MapEntry(key, value.toString()));
    }
  }

  static String of(AppLang lang, String key) {
    final table = _tables[lang] ?? _tables[AppLang.ar];
    final value = table?[key];
    if (value != null && value.isNotEmpty) {
      return value;
    }
    return key;
  }
}

class KioskText {
  const KioskText(this.lang);

  final AppLang lang;

  String _t(String key) => KioskStrings.of(lang, key);

  String get unpaid => _t('unpaid');
  String get paid => _t('paid');
  String get dontLeave => _t('dontLeave');
  String get insertOrScan => _t('insertOrScan');
  String get waitingCash => _t('waitingCash');
  String get armingCash => _t('armingCash');
  String get cashReady => _t('cashReady');
  String get cashOffline => _t('cashOffline');
  String get waitingQr => _t('waitingQr');
  String get preparing => _t('preparing');
  String get machineOffline => _t('machineOffline');
  String get paySavedNoCup => _t('paySavedNoCup');
  String get starting => _t('starting');
  String get phone => _t('phone');
  String get whatsapp => _t('whatsapp');
  String get email => _t('email');
  String get connectedOk => _t('connectedOk');
  String get connectedFault => _t('connectedFault');
  String get portOpenNoReply => _t('portOpenNoReply');
  String get disconnected => _t('disconnected');
  String get version => _t('version');
  String get english => _t('english');
  String get arabic => _t('arabic');
  String get cash => _t('cash');
  String get qr => _t('qr');
  String get inserted => _t('inserted');
  String get remaining => _t('remaining');
  String get paymobMissing => _t('paymobMissing');
}
