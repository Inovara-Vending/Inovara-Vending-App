import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app/vending_app.dart';
import 'core/localization/kiosk_text.dart';
import 'features/cloud/data/trusted_http.dart';

export 'app/vending_app.dart';
export 'core/config/app_version.dart' show kioskVersion;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await installKioskHttp();
  await KioskStrings.load();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const InovaraVendingApp());
}
