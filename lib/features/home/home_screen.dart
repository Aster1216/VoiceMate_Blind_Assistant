import 'dart:async';

import 'package:flutter/material.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../../core/localization/app_language.dart';
import '../commands/application/command_processor.dart';
import '../commands/domain/voice_command.dart';
import '../speech/data/amharic_speech_api.dart';
import '../telegram/data/tdlib_service.dart';
import '../telegram/presentation/telegram_login_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    required this.language,
    required this.onLanguageChanged,
    super.key,
  });

  final AppLanguage language;
  final ValueChanged<AppLanguage> onLanguageChanged;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final SpeechToText _speech = SpeechToText();
  final AmharicSpeechApi _amharicSpeechApi = AmharicSpeechApi();
  final CommandProcessor _commandProcessor = CommandProcessor();

  // Shared Telegram service used by the login screen.
  final TdlibService _telegramService = TdlibService();

  bool _speechAvailable = false;
  bool _isListening = false;
  bool _isInitializing = false;
  bool _isProcessingResult = false;
  bool _usingAmharicBackend = false;

  String _recognizedText = '';
  String _statusMessage = '';
  String _localeDebugText = 'Speech languages not checked yet';

  List<LocaleName> _availableLocales = [];

  bool get _am => widget.language == AppLanguage.amharic;

  @override
  Widget build(BuildContext context) {
    final title = _am
        ? 'ወደ VoiceMate እንኳን በደህና መጡ'
        : 'Welcome to VoiceMate';

    final intro = _am
        ? 'በድምፅዎ ቴሌግራምን ለመጠቀም የሚያግዝ መተግበሪያ'
        : 'A voice-first way to use your Telegram account.';

    final micLabel = _isListening
        ? (_am ? 'ማዳመጥ አቁም' : 'Stop listening')
        : (_am ? 'ማዳመጥ ጀምር' : 'Start listening');

    return Scaffold(
      appBar: AppBar(
        title: const Text('VoiceMate'),
        actions: [
          PopupMenuButton<AppLanguage>(
            tooltip: _am ? 'ቋንቋ ቀይር' : 'Change language',
            enabled: !_isListening && !_isInitializing,
            onSelected: widget.onLanguageChanged,
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: AppLanguage.amharic,
                child: Text('አማርኛ'),
              ),
              PopupMenuItem(
                value: AppLanguage.english,
                child: Text('English'),
              ),
            ],
            icon: const Icon(Icons.language),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(
                  Icons.record_voice_over,
                  size: 76,
                  semanticLabel: 'VoiceMate',
                ),
                const SizedBox(height: 24),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: Theme.of(context)
                      .textTheme
                      .headlineSmall
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                Text(
                  intro,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium,
                ),

                // Connect Telegram button.
                const SizedBox(height: 24),
                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: OutlinedButton.icon(
                    onPressed: (_isListening || _isInitializing)
                        ? null
                        : () {
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => TelegramLoginScreen(
                                  language: widget.language,
                                  service: _telegramService,
                                ),
                              ),
                            );
                          },
                    icon: const Icon(Icons.send),
                    label: Text(
                      _am ? 'ቴሌግራምን አገናኝ' : 'Connect Telegram',
                      style: const TextStyle(fontSize: 17),
                    ),
                  ),
                ),

                const SizedBox(height: 24),
                SizedBox(
                  width: double.infinity,
                  height: 76,
                  child: FilledButton.icon(
                    onPressed:
                        _isInitializing ? null : _toggleListening,
                    icon: Icon(
                      _isListening ? Icons.stop : Icons.mic,
                      size: 30,
                    ),
                    label: Text(
                      _isInitializing
                          ? (_am
                              ? 'በመዘጋጀት ላይ...'
                              : 'Initializing...')
                          : micLabel,
                      style: const TextStyle(fontSize: 20),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _statusMessage.isEmpty
                        ? (_am
                            ? 'ለመናገር ማዳመጥ ጀምርን ይጫኑ።'
                            : 'Press Start listening and speak.')
                        : _statusMessage,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
                const SizedBox(height: 16),

                // Recognized speech.
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _am
                            ? 'የታወቀው ንግግር:'
                            : 'Recognized speech:',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _recognizedText.isEmpty
                            ? (_am
                                ? 'እዚህ የተናገሩት ቃላት ይታያሉ።'
                                : 'Your spoken words will appear here.')
                            : _recognizedText,
                        style: Theme.of(context).textTheme.bodyLarge,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),

                // Speech engine diagnostic.
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: Theme.of(context).colorScheme.outline,
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _am
                            ? 'የአማርኛ የድምፅ ስርዓት'
                            : 'AVAILABLE SPEECH LANGUAGES',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 12),
                      SelectableText(
                        _localeDebugText,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  _am
                      ? 'ቴሌግራምን በማገናኘት የድምፅ ትእዛዞችን ይጠቀሙ።'
                      : 'Connect Telegram to begin using voice commands with your account.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // Start or stop the correct speech engine.
  Future<void> _toggleListening() async {
    if (_isInitializing) return;

    if (_isListening) {
      if (_usingAmharicBackend) {
        await _stopAmharicRecording();
      } else {
        await _speech.stop();

        if (mounted) {
          setState(() {
            _isListening = false;
            _statusMessage = 'Listening stopped.';
          });
        }
      }
      return;
    }

    if (_am) {
      await _startAmharicRecording();
    } else {
      await _startEnglishListening();
    }
  }

  // AMHARIC: Record audio on the phone.
  Future<void> _startAmharicRecording() async {
    setState(() {
      _isInitializing = true;
      _usingAmharicBackend = true;
      _recognizedText = '';
      _statusMessage = 'የአማርኛ ድምፅ ስርዓትን በመክፈት ላይ...';
      _localeDebugText =
          'Hohe Amharic ONNX backend\n'
          'Server: configured in AmharicSpeechApi';
    });

    try {
      await _amharicSpeechApi.startRecording();

      if (!mounted) return;

      setState(() {
        _isListening = true;
        _statusMessage = 'አሁን ይናገሩ...';
      });
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _isListening = false;
        _usingAmharicBackend = false;
        _statusMessage = 'የድምፅ ስህተት: $error';
      });
    } finally {
      if (mounted) {
        setState(() {
          _isInitializing = false;
        });
      }
    }
  }

  // AMHARIC: Stop recording, upload audio and receive transcription.
  Future<void> _stopAmharicRecording() async {
    setState(() {
      _isInitializing = true;
      _isListening = false;
      _statusMessage = 'ድምፁን በመተንተን ላይ...';
    });

    try {
      final transcription =
          await _amharicSpeechApi.stopAndTranscribe();

      if (!mounted) return;

      setState(() {
        _recognizedText = transcription;
        _statusMessage = 'ንግግሩ በትክክል ታውቋል።';
      });

      await _processRecognizedText(transcription);
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _statusMessage = 'የአማርኛ ድምፅ ስህተት: $error';
      });
    } finally {
      _usingAmharicBackend = false;

      if (mounted) {
        setState(() {
          _isInitializing = false;
        });
      }
    }
  }

  // ENGLISH: Use Android speech recognition.
  Future<void> _startEnglishListening() async {
    setState(() {
      _isInitializing = true;
      _usingAmharicBackend = false;
      _statusMessage = 'Initializing English speech recognition...';
      _recognizedText = '';
    });

    try {
      if (!_speechAvailable) {
        _speechAvailable = await _speech.initialize(
          onStatus: (status) {
            if (!mounted) return;

            if (status == 'notListening' || status == 'done') {
              setState(() {
                _isListening = false;
              });
            }
          },
          onError: (error) {
            if (!mounted) return;

            setState(() {
              _isListening = false;
              _statusMessage = 'Speech error: ${error.errorMsg}';
            });
          },
        );

        if (_speechAvailable) {
          _availableLocales = await _speech.locales();

          if (mounted) {
            setState(() {
              _localeDebugText = _availableLocales.isEmpty
                  ? 'No speech languages returned by the recognition service.'
                  : _availableLocales
                      .map(
                        (locale) =>
                            '${locale.name} (${locale.localeId})',
                      )
                      .join('\n');
            });
          }
        }
      }

      if (!mounted) return;

      if (!_speechAvailable) {
        setState(() {
          _statusMessage = 'Speech recognition is unavailable.';
        });
        return;
      }

      final locale = _findEnglishLocale();

      if (locale == null) {
        setState(() {
          _statusMessage =
              'No English speech recognition language was found.';
        });
        return;
      }

      setState(() {
        _statusMessage = 'Listening... Speak now.';
      });

      await _speech.listen(
        onResult: (result) {
          if (!mounted) return;

          setState(() {
            _recognizedText = result.recognizedWords;
          });

          if (result.finalResult) {
            unawaited(
              _processRecognizedText(result.recognizedWords),
            );
          }
        },
        listenOptions: SpeechListenOptions(
          localeId: locale.localeId,
          partialResults: true,
          cancelOnError: true,
          listenMode: ListenMode.dictation,
        ),
      );

      if (mounted) {
        setState(() {
          _isListening = _speech.isListening;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _statusMessage = 'Speech error: $error';
          _isListening = false;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _isInitializing = false;
        });
      }
    }
  }

  LocaleName? _findEnglishLocale() {
    final matches = _availableLocales.where((locale) {
      final id =
          locale.localeId.toLowerCase().replaceAll('_', '-');

      return id == 'en' || id.startsWith('en-');
    }).toList();

    if (matches.isEmpty) return null;

    for (final locale in matches) {
      final id =
          locale.localeId.toLowerCase().replaceAll('_', '-');

      if (id == 'en-us') return locale;
    }

    return matches.first;
  }

  // Process recognized speech and respond to voice commands.
  Future<void> _processRecognizedText(String text) async {
    if (text.trim().isEmpty ||
        !mounted ||
        _isProcessingResult) {
      return;
    }

    _isProcessingResult = true;

    try {
      final result = _commandProcessor.process(text);

      // Handle message confirmation.
      if (result.status == CommandStatus.confirmationRequired) {
        final command = result.command!;

        final confirmed = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) => AlertDialog(
            title: Text(
              _am ? 'መልዕክት ማረጋገጫ' : 'Confirm message',
            ),
            content: Text(
              _am
                  ? 'ለ${command.recipientName} ይህን መልዕክት መላክ ይፈልጋሉ?\n\n'
                      '${command.messageText}'
                  : 'Send this message to ${command.recipientName}?\n\n'
                      '${command.messageText}',
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.pop(dialogContext, false);
                },
                child: Text(_am ? 'ይቅር' : 'Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  Navigator.pop(dialogContext, true);
                },
                child: Text(_am ? 'አረጋግጥ' : 'Confirm'),
              ),
            ],
          ),
        );

        if (!mounted) return;

        final confirmationResult =
            _commandProcessor.confirmPendingCommand(
          confirmed: confirmed == true,
        );

        setState(() {
          _statusMessage =
              confirmationResult.status == CommandStatus.ready
                  ? (_am
                      ? 'ተረጋግጧል። የቴሌግራም ግንኙነት ሲጨመር ይላካል።'
                      : 'Confirmed. Ready for Telegram integration.')
                  : (_am
                      ? 'መልዕክት መላኩ ተሰርዟል።'
                      : 'Message cancelled.');
        });

        return;
      }

      if (!mounted) return;

      String message;

      switch (result.status) {
        case CommandStatus.unknown:
          message = _am
              ? 'ትእዛዙን አልተረዳሁም። እባክዎ እንደገና ይሞክሩ።'
              : 'I did not understand that command. Please try again.';
          break;

        case CommandStatus.invalid:
          message = result.message;
          break;

        case CommandStatus.cancelled:
          message = _am
              ? 'ትእዛዙ ተሰርዟል።'
              : 'Command cancelled.';
          break;

        case CommandStatus.confirmationRequired:
          message = '';
          break;

        case CommandStatus.ready:
          final intent = result.command?.intent;

          switch (intent) {
            case VoiceIntent.help:
              message = _am
                  ? '''VoiceMate እርዳታ

የሚገኙ የትእዛዝ አይነቶች፦

1. መልዕክት መላክ
2. መልዕክቶችን ማንበብ
3. ያልተነበቡ መልዕክቶችን ማንበብ
4. የመጨረሻውን መልዕክት ማንበብ
5. ውይይቶችን ማየት
6. እውቂያዎችን መፈለግ
7. መልዕክቶችን መፈለግ

የቴሌግራም ተግባራት በቀጣይ ይጨመራሉ።'''
                  : '''VoiceMate Help

Available command categories:

1. Send messages
2. Read messages
3. Read unread messages
4. Read the latest message
5. View conversations
6. Search contacts
7. Search messages

Telegram actions will be integrated in the next development stage.''';
              break;

            case VoiceIntent.repeat:
              message = _am
                  ? 'የመድገም ትእዛዝ ታውቋል።'
                  : 'Repeat command recognized.';
              break;

            case VoiceIntent.changeLanguage:
              message = _am
                  ? 'ቋንቋውን ለመቀየር ከላይ ያለውን የቋንቋ ምልክት ይጠቀሙ።'
                  : 'Use the language button above to change languages.';
              break;

            case VoiceIntent.cancel:
            case VoiceIntent.stop:
              message = _am
                  ? 'ትእዛዙ ተሰርዟል።'
                  : 'Command stopped or cancelled.';
              break;

            case VoiceIntent.unknown:
            case VoiceIntent.sendMessage:
            case VoiceIntent.readMessages:
            case VoiceIntent.readUnreadMessages:
            case VoiceIntent.readLastMessage:
            case VoiceIntent.readChat:
            case VoiceIntent.listChats:
            case VoiceIntent.searchContact:
            case VoiceIntent.searchMessage:
            case VoiceIntent.replyMessage:
            case null:
              message = _am
                  ? 'ትእዛዙ ታውቋል። የቴሌግራም ግንኙነት ሲጨመር ይህ ተግባር ይሰራል።'
                  : 'Command recognized. This feature will work after Telegram integration.';
              break;
          }
          break;
      }

      setState(() {
        _statusMessage = message;
      });
    } finally {
      _isProcessingResult = false;
    }
  }

  @override
  void dispose() {
    unawaited(_speech.stop());
    unawaited(_amharicSpeechApi.dispose());
    _telegramService.dispose();
    super.dispose();
  }
}