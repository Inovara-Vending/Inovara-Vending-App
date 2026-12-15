import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../../core/localization/kiosk_text.dart';
import '../../payment/data/free_mode.dart';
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
    required this.priceBadge,
    required this.accent,
    required this.shopIdleSeconds,
    required this.imageUrls,
    required this.imagePaths,
    required this.lines,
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
  final Color priceBadge;
  final Color accent;
  final int shopIdleSeconds;
  final Map<String, String> imageUrls;
  final Map<String, String> imagePaths;
  final Map<String, String> lines;

  /// Customer-facing copy stored on the machine screen record.
  String tx(AppLang lang, String key, String arabic, String english) {
    final stored = lines[lang == AppLang.ar ? '${key}_ar' : '${key}_en'];
    if (stored != null && stored.trim().isNotEmpty) {
      return stored.trim();
    }
    return lang == AppLang.ar ? arabic : english;
  }

  String money(AppLang lang, int amount) {
    final unit = tx(lang, 'currency', 'جنيه', 'E£');
    return lang == AppLang.ar ? '$amount $unit' : '$unit $amount';
  }

  String cupsText(AppLang lang, int count) {
    if (count == 1) {
      return tx(lang, 'cup_one', '1 كوب', '1 cup');
    }
    return tx(lang, 'cup_many', '{count} أكواب', '{count} cups').replaceAll('{count}', '$count');
  }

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
    priceBadge: Color(0xFFFFD60A),
    accent: Color(0xFF7CFFB2),
    shopIdleSeconds: 90,
    imageUrls: <String, String>{},
    imagePaths: <String, String>{},
    lines: <String, String>{},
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

    final lines = <String, String>{};
    json.forEach((key, value) {
      if (value is String && value.trim().isNotEmpty && value.trim() != 'null') {
        lines[key.toString()] = value.trim();
      }
    });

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
      priceBadge: _color(json['price_badge_color'], fallback.priceBadge),
      accent: _color(json['accent_color'], fallback.accent),
      shopIdleSeconds: idle is num ? idle.toInt().clamp(15, 600) : fallback.shopIdleSeconds,
      imageUrls: stringMap('images'),
      imagePaths: stringMap('image_paths'),
      lines: lines,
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
    if (screenJson != null && screenJson.containsKey('free_mode')) {
      await FreeModeStore.save(_freeModeFlag(screenJson['free_mode']));
    }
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
      final url = resolveKioskImageUrl(
        imageUrl: next.imageUrls[slot],
        imagePath: next.imagePaths[slot],
        apiBaseUrl: apiBaseUrl,
      );
      final previousUrl = saved['$slot.url'] ?? '';
      final previousPath = saved[slot] ?? '';
      if (url == null) {
        if (previousPath.isNotEmpty) {
          await _dropCachedFile(previousPath);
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
        final type = (response.headers['content-type'] ?? '').toLowerCase();
        final looksLikeImage = type.isEmpty || type.contains('image') || type.contains('octet-stream');
        if (response.statusCode >= 400 || response.bodyBytes.length < 32 || !looksLikeImage) {
          throw HttpException('HTTP ${response.statusCode} $type');
        }
        final file = File('${folder.path}/${_cacheFileName(slot, url, type)}');
        await file.writeAsBytes(response.bodyBytes, flush: true);
        if (previousPath.isNotEmpty && previousPath != file.path) {
          await _dropCachedFile(previousPath);
        }
        _deleteOtherSlotFiles(folder, slot, file.path);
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

}

bool _freeModeFlag(Object? value) {
  if (value is bool) {
    return value;
  }
  if (value is num) {
    return value != 0;
  }
  final text = value?.toString().toLowerCase();
  return text == 'true' || text == '1';
}

/// Picks the URL the kiosk should download.
///
/// The device payload sends the public media URL in `images`. Older payloads
/// also copied that same absolute URL into `image_paths`. A relative storage
/// path is joined to the API host; an absolute URL is used as-is.
String? resolveKioskImageUrl({
  String? imageUrl,
  String? imagePath,
  String? apiBaseUrl,
}) {
  final absolute = _absoluteHttp(imageUrl) ?? _absoluteHttp(imagePath);
  if (absolute != null) {
    return absolute;
  }
  final path = imagePath?.trim() ?? '';
  final base = apiBaseUrl?.trim() ?? '';
  if (path.isEmpty || base.isEmpty) {
    return null;
  }
  final uri = Uri.tryParse(base);
  if (uri == null || uri.host.isEmpty) {
    return null;
  }
  final port = uri.hasPort ? ':${uri.port}' : '';
  var clean = path.replaceFirst(RegExp(r'^/+'), '');
  if (clean.startsWith('storage/')) {
    clean = clean.substring('storage/'.length);
  }
  return '${uri.scheme}://${uri.host}$port/storage/$clean';
}

String? _absoluteHttp(String? value) {
  final text = value?.trim() ?? '';
  if (text.isEmpty) {
    return null;
  }
  final uri = Uri.tryParse(text);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    return null;
  }
  if (uri.scheme != 'http' && uri.scheme != 'https') {
    return null;
  }
  return text;
}

String _cacheFileName(String slot, String url, String contentType) {
  final token = _fnv1a(url).toRadixString(16);
  final segments = Uri.tryParse(url)?.pathSegments.where((part) => part.isNotEmpty).toList() ?? const <String>[];
  final leaf = segments.isEmpty ? 'image' : segments.last;
  final safeLeaf = leaf.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  final ext = _extension(url, contentType);
  final named = safeLeaf.toLowerCase().endsWith(ext) ? safeLeaf : '$safeLeaf$ext';
  return '$slot-$token-$named';
}

void _deleteOtherSlotFiles(Directory folder, String slot, String keepPath) {
  for (final entity in folder.listSync()) {
    if (entity is! File || entity.path == keepPath) {
      continue;
    }
    final name = entity.uri.pathSegments.isEmpty ? '' : entity.uri.pathSegments.last;
    if (name.startsWith('$slot-') || name.startsWith('$slot.')) {
      try {
        entity.deleteSync();
      } on FileSystemException {
        // The new file is already written.
      }
    }
  }
}

Future<void> _dropCachedFile(String path) async {
  if (path.isEmpty) {
    return;
  }
  try {
    await FileImage(File(path)).evict();
  } on Object {
    // The image may never have been decoded.
  }
  final file = File(path);
  if (file.existsSync()) {
    try {
      file.deleteSync();
    } on FileSystemException {
      // A later sync can replace it.
    }
  }
}

int _fnv1a(String value) {
  var hash = 0x811C9DC5;
  for (final unit in value.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash;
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
            key: ValueKey<String>(file.path),
            fit: fit,
            gaplessPlayback: true,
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
