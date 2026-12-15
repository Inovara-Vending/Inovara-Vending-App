import 'package:flutter/material.dart';
import 'package:inovara_vending/core/localization/kiosk_text.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:inovara_vending/features/cloud/data/kiosk_screen.dart';
import 'package:inovara_vending/main.dart';
import 'package:inovara_vending/features/machine/domain/orange_protocol.dart';
import 'package:inovara_vending/features/machine/data/serial_link.dart';
import 'package:inovara_vending/features/service/presentation/service_page.dart';
import 'package:inovara_vending/features/payment/data/cash_reader.dart';
import 'package:inovara_vending/features/cloud/data/local_outbox.dart';
import 'package:inovara_vending/features/payment/data/free_mode.dart';
import 'package:inovara_vending/features/payment/data/paymob.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await KioskStrings.load();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('Shop opens without vending before payment', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const InovaraVendingApp());
    expect(find.text('جاري التشغيل'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pump();

    expect(find.text('اضغط للشراء'), findsOneWidget);
    expect(find.textContaining('3.0.9'), findsOneWidget);
    await tester.tap(find.text('اضغط للشراء'));
    await tester.pump();

    expect(find.text('اختر الأكواب'), findsOneWidget);
    expect(find.text('جاري تحضير عصيرك الطازج...'), findsNothing);

    expect(find.textContaining('غير متصل'), findsWidgets);
    await tester.tap(find.text('اختر الأكواب'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // Payment page: auto cash/QR, no manual confirm button.
    expect(find.text('تم الدفع'), findsNothing);
    expect(find.textContaining('كاش'), findsWidgets);
    expect(find.text('QR'), findsOneWidget);
  });

  testWidgets('order button stays pinned on a short landscape screen', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const InovaraVendingApp());
    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pump();

    expect(find.text('اضغط للشراء'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('اضغط للشراء'));
    await tester.pump();
    expect(find.text('اختر الأكواب'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('اختر الأكواب'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('QR'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow portrait keeps the order button on screen', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(480, 854);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const InovaraVendingApp());
    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pump();

    expect(find.text('اضغط للشراء'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('اضغط للشراء'));
    await tester.pump();
    expect(find.text('اختر الأكواب'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('checkout URL uses the Egypt Paymob page', () {
    expect(
      paymobCheckoutUrl(publicKey: 'pk_test', clientSecret: 'csk_test'),
      'https://eg.checkout.paymob.com/?publicKey=pk_test&clientSecret=csk_test',
    );
  });

  test('empty Paymob config lists the missing fields', () {
    const config = MachineConfig(
      priceEgp: 0,
      secretKey: '',
      publicKey: '',
      apiKey: '',
      integrationId: 0,
      currency: 'EGP',
    );
    expect(config.paymobReady, isFalse);
    expect(config.missingPaymobFields, contains('Secret Key'));
    expect(config.missingPaymobFields, contains('سعر الكوب بالجنيه'));
  });

  test('order frame matches the factory layout', () {
    final frame = OrangeCommands.order(1);
    expect(frame.first, 0x4A);
    expect(frame[1], 0x01);
    expect(frame[2], 0x01);
    expect(frame[3], 0x01);
    expect(frame[4], 0x01);
    expect(frame.last, 0x54);
    final parser = FrameParser();
    final parsed = parser.add(frame);
    expect(parsed, hasLength(1));
    expect(parsed.single.command, 0x01);
    expect(parsed.single.data, <int>[1]);
  });

  test('CRC-16/MODBUS matches the standard check vector', () {
    final crc = crc16Modbus('123456789'.codeUnits);
    expect(crc, 0x4B37);
  });

  test('status query has an empty data field', () {
    final parsed = FrameParser().add(OrangeCommands.queryStatus()).single;
    expect(parsed.command, 0x06);
    expect(parsed.data, isEmpty);
  });

  test('a machine error frame is described', () {
    final encoded = OrangeFrame(0x02, const <int>[0x01]).encode();
    final parsed = FrameParser().add(encoded).single;
    expect(describeFrame(parsed), 'عطل إنزال الكوب');
  });

  test('debug door frame uses action 0x08', () {
    final frame = OrangeCommands.debug(0x08, true);
    expect(frame[2], 0x04);
    expect(frame[4], 0x08);
    expect(frame[5], 0x01);
    final parsed = FrameParser().add(frame).single;
    expect(parsed.command, 0x04);
    expect(parsed.data, <int>[0x08, 0x01]);
  });

  test('cash protocol config maps auto/mdb/ict', () {
    const auto = MachineConfig(
      priceEgp: 25,
      secretKey: '',
      publicKey: '',
      apiKey: '',
      integrationId: 0,
      currency: 'EGP',
      cashProtocol: 'auto',
    );
    const ict = MachineConfig(
      priceEgp: 25,
      secretKey: '',
      publicKey: '',
      apiKey: '',
      integrationId: 0,
      currency: 'EGP',
      cashProtocol: 'ict',
      cashDenoms: <int>[10, 20, 50, 100, 200],
    );
    expect(auto.cashProtocolEnum, CashProtocol.modbus);
    expect(ict.cashProtocolEnum.name, 'ict');
    expect(ict.cashDenoms.first, 10);
  });

  testWidgets('service settings show the free test switch', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: ServicePage(link: SerialLink())));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('إعدادات الزبون والماكينة'), findsOneWidget);
    expect(find.text('سعر كوب واحد'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byType(Switch),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('وضع مجاني للتجربة'), findsOneWidget);
    expect(find.text('الدفع شغّال'), findsOneWidget);
    expect(find.text('اطلب كوب واحد للتجربة'), findsOneWidget);

    await tester.tap(find.byType(Switch));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('مجاني — الدفع متوقف'), findsOneWidget);
    expect(await FreeModeStore.load(), isTrue);
  });

  test('dashboard image URLs are downloaded as-is', () {
    const api = 'https://vending-api.inovara.net/api/v1/device';
    const media = 'https://vending-api.inovara.net/storage/42/background.jpg';

    // The live API copies the absolute media URL into image_paths. Prefixing
    // /storage/ again made every dashboard upload fail to reach the tablet.
    expect(
      resolveKioskImageUrl(imageUrl: media, imagePath: media, apiBaseUrl: api),
      media,
    );
    expect(
      resolveKioskImageUrl(imageUrl: null, imagePath: media, apiBaseUrl: api),
      media,
    );
    expect(
      resolveKioskImageUrl(imageUrl: null, imagePath: '42/product.png', apiBaseUrl: api),
      'https://vending-api.inovara.net/storage/42/product.png',
    );
    expect(
      resolveKioskImageUrl(imageUrl: null, imagePath: '/storage/42/logo.webp', apiBaseUrl: api),
      'https://vending-api.inovara.net/storage/42/logo.webp',
    );
    expect(resolveKioskImageUrl(imageUrl: null, imagePath: null, apiBaseUrl: api), isNull);

    final screen = KioskScreen.fromRemote(<String, dynamic>{
      'images': <String, String>{'background': media},
      'image_paths': <String, String>{'background': media},
    });
    expect(screen.imageUrls['background'], media);
    expect(screen.imagePaths['product'], isNull);
  });

  test('screen copy and colors come from the machine record', () {
    final screen = KioskScreen.fromRemote(<String, dynamic>{
      'pay_lead_ar': 'ادفع بالطريقة اللي تحبها',
      'currency_ar': 'ج.م',
      'cup_many_ar': '{count} كوب',
      'price_badge_color': '#112233',
      'accent_color': '#ABCDEF',
    });
    expect(screen.tx(AppLang.ar, 'pay_lead', 'قديم', 'old'), 'ادفع بالطريقة اللي تحبها');
    expect(screen.tx(AppLang.en, 'pay_lead', 'قديم', 'old'), 'old');
    expect(screen.money(AppLang.ar, 25), '25 ج.م');
    expect(screen.cupsText(AppLang.ar, 3), '3 كوب');
    expect(screen.priceBadge, const Color(0xFF112233));
    expect(screen.accent, const Color(0xFFABCDEF));
  });

  test('kiosk strings load from the language files', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await KioskStrings.load();
    expect(KioskText(AppLang.ar).starting, 'جاري التشغيل');
    expect(KioskText(AppLang.en).starting, 'Starting');
    expect(KioskText(AppLang.ar).paid, 'تم الدفع');
    expect(KioskText(AppLang.en).cash, 'Cash');
  });

  test('offline sales stay queued until they upload', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await LocalOutbox.add(
      const OutboxJob(
        id: 'sale-1',
        kind: OutboxKind.sale,
        body: <String, dynamic>{
          'cups': 2,
          'amount_egp': 50,
          'method': 'cash',
          'external_reference': 'sale-1',
          'happened_at': '2026-12-16T00:00:00.000',
        },
      ),
    );
    await LocalOutbox.enqueueConfig(<String, dynamic>{'price_egp': 30});
    await LocalOutbox.enqueueConfig(<String, dynamic>{'free_mode': true});
    final pending = await LocalOutbox.pending();
    expect(pending.map((job) => job.id), containsAll(<String>['sale-1', 'config']));
    expect(pending.firstWhere((job) => job.kind == OutboxKind.config).body['price_egp'], 30);
    expect(pending.firstWhere((job) => job.kind == OutboxKind.config).body['free_mode'], true);
    await LocalOutbox.remove('sale-1');
    final left = await LocalOutbox.pending();
    expect(left.map((job) => job.kind), [OutboxKind.config]);
  });

  test('free mode stays off until the service switch saves it', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    expect(await FreeModeStore.load(), isFalse);
    await FreeModeStore.save(true);
    expect(await FreeModeStore.load(), isTrue);
    await FreeModeStore.save(false);
    expect(await FreeModeStore.load(), isFalse);
  });

  test('payment arms the MDB232 acceptor with 8N1 enable', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('com.inovara.vending/cash');
    final writes = <List<int>>[];
    String? parity;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'open') {
        parity = (call.arguments as Map)['parity'] as String?;
        return null;
      }
      if (call.method == 'write') {
        final data = (call.arguments as Map)['data'] as Uint8List;
        writes.add(data.toList());
        return null;
      }
      if (call.method == 'drain') {
        return Uint8List.fromList(<int>[0x00]);
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });

    final reader = CashReader(juicePort: '/dev/ttyS3', protocol: CashProtocol.mdb232);
    final opened = await reader.open('/dev/ttyS4', fallbacks: const <String>[]);
    expect(opened, isTrue);
    expect(parity, 'none');
    expect(reader.activeProtocol, CashProtocol.mdb232);

    final armed = await reader.arm(amountEgp: 25);
    expect(armed, isTrue);
    final flat = writes.expand((chunk) => chunk).toList();
    expect(flat, contains(0x34));
    expect(flat, containsAll(<int>[0x34, 0xFF, 0xFF, 0xFF, 0xFF]));
    expect(flat, isNot(contains(0x3E)));
    await reader.close();
  });

  test('payment speaks MODBUS-RTU to the ttyS4 cash board', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('com.inovara.vending/cash');
    final writes = <List<int>>[];
    String? parity;
    // The board answers a read with 2 registers; reg0 = 10 EGP note.
    final creditFrame = <int>[0x01, 0x03, 0x04, 0x00, 0x0A, 0x00, 0x00, 0xDA, 0x31];
    var drainCount = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'open') {
        parity = (call.arguments as Map)['parity'] as String?;
        return null;
      }
      if (call.method == 'write') {
        final data = (call.arguments as Map)['data'] as Uint8List;
        writes.add(data.toList());
        return null;
      }
      if (call.method == 'drain') {
        drainCount += 1;
        // Idle frame (regs 0) on the probe, then the credit frame.
        return Uint8List.fromList(drainCount <= 1
            ? <int>[0x01, 0x03, 0x04, 0x00, 0x00, 0x00, 0x00, 0xFA, 0x33]
            : creditFrame);
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final reader = CashReader(juicePort: '/dev/ttyS3');
    final opened = await reader.open('/dev/ttyS4', fallbacks: const <String>[]);
    expect(opened, isTrue);
    expect(parity, 'none');
    expect(reader.activeProtocol, CashProtocol.modbus);

    final credits = <int>[];
    final sub = reader.credits.listen(credits.add);
    final armed = await reader.arm(amountEgp: 25);
    expect(armed, isTrue);

    // Every write must be a valid MODBUS-RTU frame (addr 0x01 + good CRC),
    // and must NOT carry raw MDB bytes.
    for (final frame in writes) {
      expect(frame.first, 0x01);
      expect(frame, isNot(contains(0x3E)));
    }
    final readFrame = writes.firstWhere((f) => f.length >= 2 && f[1] == 0x03);
    expect(readFrame.sublist(0, 6), <int>[0x01, 0x03, 0x00, 0x00, 0x00, 0x08]);
    expect(readFrame.sublist(6), <int>[0x44, 0x0C]);

    // Feed the credit frame through a poll tick.
    await Future<void>.delayed(const Duration(milliseconds: 260));
    expect(reader.insertedEgp, 10);
    expect(credits, contains(10));

    await sub.cancel();
    await reader.close();
  });
}
