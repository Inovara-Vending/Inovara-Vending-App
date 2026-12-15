import 'dart:io';

import 'package:flutter/services.dart';

/// Older Android tablets do not know Let's Encrypt's 2026 "Root YE" chain.
/// The public CA certificates in [asset] are added beside the normal roots
/// so HTTPS to the API still verifies. This does not accept unknown certificates.
class KioskHttpOverrides extends HttpOverrides {
  KioskHttpOverrides(this.context);

  final SecurityContext context;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(this.context);
  }
}

Future<void> installKioskHttp() async {
  try {
    final context = SecurityContext(withTrustedRoots: true);
    final data = await rootBundle.load('assets/certs/letsencrypt.pem');
    context.setTrustedCertificatesBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
    HttpOverrides.global = KioskHttpOverrides(context);
  } on Object {
    // Keep the default trust store if the bundle cannot be read.
  }
}
