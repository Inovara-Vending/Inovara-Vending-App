import 'package:flutter_test/flutter_test.dart';

import 'package:inovara_vending/main.dart';
import 'package:inovara_vending/machine/orange_protocol.dart';
import 'package:inovara_vending/payment/paymob.dart';

void main() {
  testWidgets('Cash does not make a cup before payment is confirmed', (WidgetTester tester) async {
    await tester.pumpWidget(const InovaraVendingApp());
    expect(find.text('جاري التشغيل'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pump();

    expect(find.text('المس الشاشة'), findsOneWidget);
    expect(find.text('نسخة 2.0.5'), findsOneWidget);
    await tester.tap(find.text('المس الشاشة'));
    await tester.pump();

    expect(find.text('فيديو الإعلان'), findsOneWidget);
    await tester.tap(find.text('اطلب الآن'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('1 كوب\n25 جنيه'), findsOneWidget);
    expect(find.text('جاري تحضير العصير'), findsNothing);

    expect(find.text('غير متصل'), findsWidgets);
    await tester.tap(find.text('رجوع'));
    await tester.pump();
    expect(find.text('فيديو الإعلان'), findsOneWidget);

    await tester.tap(find.text('اطلب الآن'));
    await tester.pump();
    await tester.tap(find.text('1 كوب\n25 جنيه'));
    await tester.pump();
    await tester.tap(find.text('كاش'));
    await tester.pumpAndSettle();

    expect(find.text('ضع 25 جنيه في الماكينة ثم اضغط تم الدفع'), findsOneWidget);
    expect(find.text('جاري تحضير العصير'), findsNothing);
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
}
