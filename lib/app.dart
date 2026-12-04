
import 'package:flutter/material.dart';
import 'core/localization/app_language.dart';
import 'features/home/home_screen.dart';

class VoiceMateApp extends StatefulWidget {
  const VoiceMateApp({super.key});

  @override
  State<VoiceMateApp> createState() => _VoiceMateAppState();
}

class _VoiceMateAppState extends State<VoiceMateApp> {
  AppLanguage _language = AppLanguage.amharic;

  void _setLanguage(AppLanguage language) {
    setState(() {
      _language = language;
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'VoiceMate',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF2457A6),
        ),
        useMaterial3: true,
        visualDensity: VisualDensity.standard,
      ),
      home: HomeScreen(
        language: _language,
        onLanguageChanged: _setLanguage,
      ),
    );
  }
}
