
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'core/localization/app_language.dart';
import 'features/home/home_screen.dart';

class VoiceMateApp extends StatefulWidget {
  const VoiceMateApp({super.key});

  @override
  State<VoiceMateApp> createState() => _VoiceMateAppState();
}

class _VoiceMateAppState extends State<VoiceMateApp> {
  static const FlutterSecureStorage _storage = FlutterSecureStorage();
  static const String _languageKey = 'voicemate_app_language';

  AppLanguage _language = AppLanguage.amharic;
  bool _languageLoaded = false;

  @override
  void initState() {
    super.initState();
    _loadSavedLanguage();
  }

  Future<void> _loadSavedLanguage() async {
    try {
      final savedLanguage = await _storage.read(key: _languageKey);

      if (savedLanguage != null) {
        final language = AppLanguage.values.firstWhere(
          (value) => value.name == savedLanguage,
          orElse: () => AppLanguage.amharic,
        );

        if (mounted) {
          setState(() {
            _language = language;
          });
        }
      }
    } catch (error) {
      debugPrint('Could not load saved language: $error');
    } finally {
      if (mounted) {
        setState(() {
          _languageLoaded = true;
        });
      }
    }
  }

  void _setLanguage(AppLanguage language) {
    if (_language != language) {
      setState(() {
        _language = language;
      });
    }

    _saveLanguage(language);
  }

  Future<void> _saveLanguage(AppLanguage language) async {
    try {
      await _storage.write(
        key: _languageKey,
        value: language.name,
      );
    } catch (error) {
      debugPrint('Could not save language: $error');
    }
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
      home: _languageLoaded
          ? HomeScreen(
              language: _language,
              onLanguageChanged: _setLanguage,
            )
          : const Scaffold(
              body: Center(
                child: CircularProgressIndicator(),
              ),
            ),
    );
  }
}
