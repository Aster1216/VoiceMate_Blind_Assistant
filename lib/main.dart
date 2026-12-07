
import 'package:flutter/material.dart';
import 'package:handy_tdlib_next/handy_tdlib_next.dart';

import 'app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    debugPrint('VOICEMATE TDLib: Initializing...');

    await TdPlugin.initialize();

    // Reduce unnecessary TDLib logs in the terminal.
    TdPlugin.instance.tdExecute(
      '{"@type":"setLogVerbosityLevel","new_verbosity_level":0}',
    );

    debugPrint('VOICEMATE TDLib: Logging verbosity reduced.');

    final clientId = TdPlugin.instance.tdCreateClientId();

    debugPrint('VOICEMATE TDLib: Native library loaded successfully.');
    debugPrint('VOICEMATE TDLib: Client ID = $clientId');
  } catch (e, stackTrace) {
    debugPrint('VOICEMATE TDLib initialization failed: $e');
    debugPrint('$stackTrace');
  }

  runApp(const VoiceMateApp());
}
