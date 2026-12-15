import 'package:flutter/material.dart';

import '../features/shop/presentation/home_page.dart';

class InovaraVendingApp extends StatelessWidget {
  const InovaraVendingApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Inovara Vending',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFE85D04),
          brightness: Brightness.light,
        ),
        scaffoldBackgroundColor: const Color(0xFFFF6B00),
        useMaterial3: true,
        fontFamily: 'Roboto',
      ),
      home: const HomePage(),
    );
  }
}
