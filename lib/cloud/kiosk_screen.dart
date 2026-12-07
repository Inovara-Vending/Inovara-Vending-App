import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const kioskScreenSlots = <String>[
  'background',
  'sleep',
  'sleep_hero',
  'product',
  'waiting',
  'logo',
];

class KioskScreen {
  const KioskScreen({
    required this.brandName,
    required this.brandAccent,
    required this.byline,
    required this.sleepHeadlineAr,
    required this.sleepHeadlineEn,
    required this.sleepCtaAr,
    required this.sleepCtaEn,
    required this.freshLabel,
    required this.productTitleAr,
    required this.productTitleEn,
    required this.buyTitleAr,
    required this.buyTitleEn,
    required this.chooseCupsAr,
    required this.chooseCupsEn,
    required this.preparingAr,
    required this.preparingEn,
    required this.pleaseWaitAr,
    required this.pleaseWaitEn,
    required this.squeezingAr,
    required this.squeezingEn,
    required this.doneAr,
    required this.doneEn,
    required this.thankYouAr,
    required this.thankYouEn,
    required this.primary,
    required this.buy,
    required this.ribbon,
    required this.shopIdleSeconds,
    required this.imageUrls,
    required this.imagePaths,
  });

  final String brandName;
  final String brandAccent;
  final String byline;
  final String sleepHeadlineAr;
  final String sleepHeadlineEn;
  final String sleepCtaAr;
  final String sleepCtaEn;
  final String freshLabel;
  final String productTitleAr;
  final String productTitleEn;
  final String buyTitleAr;
  final String buyTitleEn;
  final String chooseCupsAr;
  final String chooseCupsEn;
  final String preparingAr;
  final String preparingEn;
  final String pleaseWaitAr;
  final String pleaseWaitEn;
  final String squeezingAr;
  final String squeezingEn;
  final String doneAr;
  final String doneEn;
  final String thankYouAr;
  final String thankYouEn;
  final Color primary;
  final Color buy;
  final Color ribbon;
  final int shopIdleSeconds;
  final Map<String, String> imageUrls;
  final Map<String, String> imagePaths;

  static const fallback = KioskScreen(
    brandName: 'منعش جو',
    brandAccent: 'GO',
    byline: '— by inovara —',
    sleepHeadlineAr: 'دائماً معك لخدمتك',
    sleepHeadlineEn: 'Always here to serve you',
    sleepCtaAr: 'اضغط للشراء',
    sleepCtaEn: 'Tap to buy',
    freshLabel: '100% fresh',
    productTitleAr: 'عصير',
    productTitleEn: 'Juice',
    buyTitleAr: 'شراء',
    buyTitleEn: 'Purchase',
    chooseCupsAr: 'اختر الأكواب',
    chooseCupsEn: 'Choose cups',
    preparingAr: 'جاري تحضير عصيرك الطازج...',
    preparingEn: 'Preparing your fresh juice...',
    pleaseWaitAr: 'يرجى الانتظار',
    pleaseWaitEn: 'Please wait',
    squeezingAr: 'يتم الآن عصر البرتقال الطازج لك',
    squeezingEn: 'Fresh oranges are being squeezed for you',
    doneAr: 'تم التحضير',
    doneEn: 'Ready',
    thankYouAr: 'شكراً لك',
    thankYouEn: 'Thank you',
    primary: Color(0xFFE85D04),
    buy: Color(0xFF1E6FE8),
    ribbon: Color(0xFF1B8F4A),
    shopIdleSeconds: 90,
    imageUrls: <String, String>{},
    imagePaths: <String, String>{},
  );

  factory KioskScreen.fromRemote(Map<String, dynamic>? json) {
    if (json == null || json.isEmpty) {
      return fallback;
    }
    String text(String key, String fallbackText) {
      final value = json[key];
      if (value is String && value.trim().isNotEmpty) {
        return value.trim();
      }
      return fallbackText;
    }

    Map<String, String> stringMap(String key) {
      final raw = json[key];
      if (raw is! Map) {
        return <String, String>{};
      }
      final result = <String, String>{};
      raw.forEach((slot, value) {
        if (value is String && value.trim().isNotEmpty && value.trim() != 'null') {
          result[slot.toString()] = value.trim();
        }
      });
      return result;
    }

    final idle = json['shop_idle_seconds'];
    return KioskScreen(
      brandName: text('brand_name', fallback.brandName),
      brandAccent: text('brand_accent', fallback.brandAccent),
      byline: text('byline', fallback.byline),
      sleepHeadlineAr: text('sleep_headline_ar', fallback.sleepHeadlineAr),
      sleepHeadlineEn: text('sleep_headline_en', fallback.sleepHeadlineEn),
      sleepCtaAr: text('sleep_cta_ar', fallback.sleepCtaAr),
      sleepCtaEn: text('sleep_cta_en', fallback.sleepCtaEn),
      freshLabel: text('fresh_label', fallback.freshLabel),
      productTitleAr: text('product_title_ar', fallback.productTitleAr),
      productTitleEn: text('product_title_en', fallback.productTitleEn),
      buyTitleAr: text('buy_title_ar', fallback.buyTitleAr),
      buyTitleEn: text('buy_title_en', fallback.buyTitleEn),
      chooseCupsAr: text('choose_cups_ar', fallback.chooseCupsAr),
      chooseCupsEn: text('choose_cups_en', fallback.chooseCupsEn),
      preparingAr: text('preparing_ar', fallback.preparingAr),
      preparingEn: text('preparing_en', fallback.preparingEn),
      pleaseWaitAr: text('please_wait_ar', fallback.pleaseWaitAr),
      pleaseWaitEn: text('please_wait_en', fallback.pleaseWaitEn),
      squeezingAr: text('squeezing_ar', fallback.squeezingAr),
      squeezingEn: text('squeezing_en', fallback.squeezingEn),
      doneAr: text('done_ar', fallback.doneAr),
      doneEn: text('done_en', fallback.doneEn),
      thankYouAr: text('thank_you_ar', fallback.thankYouAr),
      thankYouEn: text('thank_you_en', fallback.thankYouEn),
      primary: _color(json['primary_color'], fallback.primary),
      buy: _color(json['buy_color'], fallback.buy),
      ribbon: _color(json['ribbon_color'], fallback.ribbon),
      shopIdleSeconds: idle is num ? idle.toInt().clamp(15, 600) : fallback.shopIdleSeconds,
      imageUrls: stringMap('images'),
      imagePaths: stringMap('image_paths'),
    );
  }
}

Color _color(Object? raw, Color fallback) {
  if (raw is! String) {
    return fallback;
  }
  var hex = raw.trim().replaceAll('#', '');
  if (hex.length == 6) {
    hex = 'FF$hex';
  }
  if (hex.length != 8) {
    return fallback;
  }
  final value = int.tryParse(hex, radix: 16);
  if (value == null) {
    return fallback;
  }
  return Color(value);
}

class KioskScreenStore extends ChangeNotifier {
  KioskScreenStore._();

  static final KioskScreenStore instance = KioskScreenStore._();
  static const _prefsKey = 'kiosk_screen_files';

  KioskScreen screen = KioskScreen.fallback;
  final Map<String, String> _files = <String, String>{};
  String _signature = '';
  Future<void>? _inflight;

  File? fileFor(String slot) {
    final path = _files[slot];
    if (path == null || path.isEmpty) {
      return null;
    }
    final file = File(path);
    if (!file.existsSync()) {
      return null;
    }
    return file;
  }

  Future<void> apply(Map<String, dynamic>? config, {String? apiBaseUrl}) {
    final previous = _inflight ?? Future<void>.value();
    final next = previous.catchError((Object _) {}).then((_) => _apply(config, apiBaseUrl));
    _inflight = next;
    next.whenComplete(() {
      if (identical(_inflight, next)) {
        _inflight = null;
      }
    });
    return next;
  }

  Future<void> _apply(Map<String, dynamic>? config, String? apiBaseUrl) async {
    final raw = config?['screen'];
    Map<String, dynamic>? screenJson;
    if (raw is Map<String, dynamic>) {
      screenJson = raw;
    } else if (raw is Map) {
      screenJson = Map<String, dynamic>.from(raw);
    }
    final next = KioskScreen.fromRemote(screenJson);
    final filesChanged = await _syncFiles(next, apiBaseUrl);
    final signature = jsonEncode(screenJson ?? <String, dynamic>{});
    if (!filesChanged && signature == _signature) {
      return;
    }
    screen = next;
    _signature = signature;
    notifyListeners();
  }

  Future<bool> _syncFiles(KioskScreen next, String? apiBaseUrl) async {
    late final SharedPreferences prefs;
    late final Directory folder;
    try {
      prefs = await SharedPreferences.getInstance();
      final root = await getApplicationDocumentsDirectory();
      folder = Directory('${root.path}/kiosk_screen');
      if (!folder.existsSync()) {
        folder.createSync(recursive: true);
      }
    } on Object {
      return false;
    }
    final saved = _readMap(prefs.getString(_prefsKey));
    _files.addAll(saved.map((key, value) => MapEntry(key, value)));
    var changed = false;

    for (final slot in kioskScreenSlots) {
      final url = _resolveUrl(next, slot, apiBaseUrl);
      final previousUrl = saved['$slot.url'] ?? '';
      final previousPath = saved[slot] ?? '';
      if (url == null) {
        if (previousPath.isNotEmpty && File(previousPath).existsSync()) {
          File(previousPath).deleteSync();
          changed = true;
        }
        saved.remove(slot);
        saved.remove('$slot.url');
        _files.remove(slot);
        continue;
      }
      if (url == previousUrl && previousPath.isNotEmpty && File(previousPath).existsSync()) {
        _files[slot] = previousPath;
        continue;
      }
      try {
        final response = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 20));
        if (response.statusCode >= 400) {
          throw HttpException('HTTP ${response.statusCode}');
        }
        final file = File('${folder.path}/$slot${_extension(url, response.headers['content-type'])}');
        await file.writeAsBytes(response.bodyBytes, flush: true);
        saved[slot] = file.path;
        saved['$slot.url'] = url;
        _files[slot] = file.path;
        changed = true;
      } on Exception {
        if (previousPath.isNotEmpty && File(previousPath).existsSync()) {
          _files[slot] = previousPath;
        }
      }
    }

    await prefs.setString(_prefsKey, jsonEncode(saved));
    return changed;
  }

  String? _resolveUrl(KioskScreen next, String slot, String? apiBaseUrl) {
    final path = next.imagePaths[slot];
    final base = apiBaseUrl;
    if (path != null && path.isNotEmpty && base != null && base.isNotEmpty) {
      final uri = Uri.tryParse(base);
      if (uri != null && uri.host.isNotEmpty) {
        final port = uri.hasPort ? ':${uri.port}' : '';
        final clean = path.replaceFirst(RegExp(r'^/+'), '');
        return '${uri.scheme}://${uri.host}$port/storage/$clean';
      }
    }
    final url = next.imageUrls[slot];
    if (url == null || url.isEmpty) {
      return null;
    }
    return url;
  }
}

Map<String, String> _readMap(String? raw) {
  if (raw == null || raw.isEmpty) {
    return <String, String>{};
  }
  final decoded = jsonDecode(raw);
  if (decoded is! Map) {
    return <String, String>{};
  }
  return decoded.map((key, value) => MapEntry(key.toString(), value?.toString() ?? ''));
}

String _extension(String url, String? contentType) {
  final type = (contentType ?? '').toLowerCase();
  if (type.contains('png')) {
    return '.png';
  }
  if (type.contains('webp')) {
    return '.webp';
  }
  final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
  if (path.endsWith('.png')) {
    return '.png';
  }
  if (path.endsWith('.webp')) {
    return '.webp';
  }
  return '.jpg';
}

class KioskPhoto extends StatelessWidget {
  const KioskPhoto({
    super.key,
    required this.slot,
    required this.asset,
    this.fit = BoxFit.cover,
  });

  final String slot;
  final String asset;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: KioskScreenStore.instance,
      builder: (context, _) {
        final file = KioskScreenStore.instance.fileFor(slot);
        if (file != null) {
          return Image.file(
            file,
            fit: fit,
            width: double.infinity,
            height: double.infinity,
            errorBuilder: (_, _, _) => Image.asset(asset, fit: fit),
          );
        }
        return Image.asset(asset, fit: fit, width: double.infinity, height: double.infinity);
      },
    );
  }
}
