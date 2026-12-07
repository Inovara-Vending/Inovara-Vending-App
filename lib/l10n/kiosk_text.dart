enum AppLang { ar, en }

class KioskText {
  const KioskText(this.lang);

  final AppLang lang;

  bool get isAr => lang == AppLang.ar;

  String get brand => 'منعش جو';
  String get byInovara => '— by inovara —';
  String get alwaysWithYou => isAr ? 'دائماً معك لخدمتك' : 'Always here to serve you';
  String get pressToBuy => isAr ? 'اضغط للشراء' : 'Tap to buy';
  String get fresh => '100% fresh';
  String get juice => isAr ? 'عصير' : 'Juice';
  String get buy => isAr ? 'شراء' : 'Purchase';
  String get chooseCups => isAr ? 'اختر الأكواب' : 'Choose cups';
  String get cup => isAr ? 'كوب' : 'cup';
  String get cups => isAr ? 'أكواب' : 'cups';
  String get egp => isAr ? 'جنيه' : 'EGP';
  String get back => isAr ? 'رجوع' : 'Back';
  String get unpaid => isAr ? 'غير مدفوع' : 'Unpaid';
  String get paid => isAr ? 'تم الدفع' : 'Paid';
  String get dontLeave =>
      isAr ? 'لا تغادر الصفحة أثناء الدفع' : 'Do not leave this page during payment';
  String get insertOrScan => isAr
      ? 'أدخل الورق في ماكينة الكاش أو امسح رمز QR'
      : 'Insert cash or scan the QR code';
  String get waitingCash => isAr ? 'في انتظار الكاش...' : 'Waiting for cash...';
  String get armingCash =>
      isAr ? 'جاري تفعيل ماكينة الكاش...' : 'Arming cash acceptor...';
  String get cashReady => isAr
      ? 'ماكينة الكاش شغالة — أدخل الورق الآن'
      : 'Cash acceptor ready — insert notes now';
  String get cashOffline =>
      isAr ? 'ماكينة الكاش غير متصلة بالمنفذ' : 'Cash acceptor not connected';
  String get waitingQr => isAr ? 'امسح الكود وادفع بفيزا من الموبايل' : 'Scan and pay with Visa';
  String get preparing => isAr ? 'جاري تحضير عصيرك الطازج...' : 'Preparing your fresh juice...';
  String get pleaseWait => isAr ? 'يرجى الانتظار' : 'Please wait';
  String get squeezing =>
      isAr ? 'يتم الآن عصر البرتقال الطازج لك' : 'Fresh oranges are being squeezed for you';
  String get done => isAr ? 'تم التحضير' : 'Ready';
  String get thankYou => isAr ? 'شكراً لك' : 'Thank you';
  String get machineOffline => isAr ? 'الماكينة غير متصلة' : 'Machine offline';
  String get paySavedNoCup =>
      isAr ? 'الدفع اتسجل والكوب لم يتعمل' : 'Payment saved, cup was not made';
  String get starting => isAr ? 'جاري التشغيل' : 'Starting';
  String get phone => isAr ? 'هاتف' : 'Phone';
  String get whatsapp => isAr ? 'واتساب' : 'WhatsApp';
  String get email => isAr ? 'البريد الإلكتروني' : 'Email';
  String get connectedOk => isAr ? 'متصل — كل شيء تمام' : 'Connected — all good';
  String get connectedFault => isAr ? 'متصل — يوجد عطل' : 'Connected — fault';
  String get portOpenNoReply => isAr ? 'منفذ مفتوح — بدون رد' : 'Port open — no reply';
  String get disconnected => isAr ? 'غير متصل' : 'Disconnected';
  String get version => isAr ? 'نسخة' : 'Version';
  String get english => 'English';
  String get arabic => 'عربي';
  String get cash => isAr ? 'كاش' : 'Cash';
  String get qr => 'QR';
  String get inserted => isAr ? 'المبلغ المدخل' : 'Inserted';
  String get remaining => isAr ? 'المتبقي' : 'Remaining';
  String get paymobMissing => isAr ? 'ناقص بيانات Paymob' : 'Paymob settings missing';
  String get orderNow => isAr ? 'اطلب الآن' : 'Order now';

  String cupsLabel(int count) => isAr
      ? (count == 1 ? '1 كوب' : '$count أكواب')
      : (count == 1 ? '1 cup' : '$count cups');

  String priceLabel(int amount) => isAr ? '$amount جنيه' : 'E£ $amount';
}
