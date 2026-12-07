
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../../core/localization/app_language.dart';
import '../commands/application/command_processor.dart';
import '../commands/domain/voice_command.dart';
import '../speech/data/amharic_speech_api.dart';
import '../telegram/data/tdlib_service.dart';
import '../telegram/presentation/telegram_chat_screen.dart';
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
  final TdlibService _telegramService = TdlibService();

  StreamSubscription<TdlibAuthStep>? _telegramStatusSubscription;
  StreamSubscription<List<TelegramChat>>? _telegramChatsSubscription;

  List<TelegramChat> _telegramChats = [];

  bool _speechAvailable = false;
  bool _isListening = false;
  bool _isInitializing = false;
  bool _isProcessingResult = false;
  bool _usingAmharicBackend = false;
  bool _telegramConnected = false;
  bool _telegramStarting = false;

  String _recognizedText = '';
  String _statusMessage = '';
  String _localeDebugText = 'Speech languages not checked yet';

  List<LocaleName> _availableLocales = [];

  bool get _am => widget.language == AppLanguage.amharic;

  @override
  void initState() {
    super.initState();

    _telegramConnected =
        _telegramService.currentAuthStep == TdlibAuthStep.ready;
    _telegramChats = _telegramService.currentChats;

    _telegramChatsSubscription = _telegramService.chatsStream.listen((chats) {
      if (!mounted) return;
      setState(() {
        _telegramChats = chats;
      });
    });

    _telegramStatusSubscription =
        _telegramService.authStepStream.listen((step) {
      if (!mounted) return;

      setState(() {
        _telegramConnected = step == TdlibAuthStep.ready;
        _telegramStarting = step == TdlibAuthStep.initializing;

        if (_telegramConnected) {
          _telegramChats = _telegramService.currentChats;
        } else if (step != TdlibAuthStep.initializing) {
          _telegramChats = [];
        }
      });
    });

    _telegramStarting = true;
    unawaited(_initializeTelegram());
  }

  Future<void> _initializeTelegram() async {
    try {
      await _telegramService.start();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _telegramStarting = false;
        _telegramConnected = false;
        _statusMessage = 'Telegram initialization failed: $error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = _am ? 'ወደ VoiceMate እንኳን በደህና መጡ' : 'Welcome to VoiceMate';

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
                const SizedBox(height: 24),
                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: OutlinedButton.icon(
                    onPressed: (_isListening ||
                            _isInitializing ||
                            _telegramConnected ||
                            _telegramStarting)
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
                    icon: Icon(
                      _telegramConnected ? Icons.check_circle : Icons.send,
                      color: _telegramConnected ? Colors.green : null,
                    ),
                    label: Text(
                      _telegramConnected
                          ? (_am ? 'ቴሌግራም ተገናኝቷል' : 'Telegram Connected')
                          : _telegramStarting
                              ? (_am
                                  ? 'ቴሌግራምን በማገናኘት ላይ...'
                                  : 'Connecting to Telegram...')
                              : (_am ? 'ቴሌግራምን አገናኝ' : 'Connect Telegram'),
                      style: const TextStyle(fontSize: 17),
                    ),
                  ),
                ),
                if (_telegramConnected) ...[
                  const SizedBox(height: 16),
                  _buildTelegramChatsSection(),
                ],
                const SizedBox(height: 24),
                SizedBox(
                  width: double.infinity,
                  height: 76,
                  child: FilledButton.icon(
                    onPressed: _isInitializing ? null : _toggleListening,
                    icon: Icon(
                      _isListening ? Icons.stop : Icons.mic,
                      size: 30,
                    ),
                    label: Text(
                      _isInitializing
                          ? (_am ? 'በመዘጋጀት ላይ...' : 'Initializing...')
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
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color:
                        Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _am ? 'የታወቀው ንግግር:' : 'Recognized speech:',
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

  Widget _buildTelegramChatsSection() {
    final title = _am ? 'የቴሌግራም ውይይቶች' : 'Your Telegram chats';
    final emptyText =
        _am ? 'ውይይቶች በመጫን ላይ ናቸው...' : 'Loading your conversations...';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        border: Border.all(
          color: Theme.of(context).colorScheme.outlineVariant,
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '$title (${_telegramChats.length})',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              IconButton(
                tooltip: _am ? 'አድስ' : 'Refresh chats',
                onPressed: _telegramConnected
                    ? () => _telegramService.refreshChats()
                    : null,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_telegramChats.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                children: [
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      emptyText,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
            )
          else
            ..._telegramChats.take(30).map((chat) {
              final subtitle = chat.lastMessageText.isNotEmpty
                  ? chat.lastMessageText
                  : (_am ? 'የቅርብ ጊዜ መልዕክት የለም' : 'No recent message');

              final chatType = chat.rawData['type'];
              final isGroup =
                  chatType is Map && chatType['@type'] == 'chatTypeGroup';

              return Column(
                children: [
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      child: Icon(
                        isGroup ? Icons.groups : Icons.person,
                      ),
                    ),
                    onTap: () => _openChat(chat),
                    title: Text(
                      chat.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: chat.unreadCount > 0
                        ? CircleAvatar(
                            radius: 12,
                            child: Text(
                              chat.unreadCount > 99
                                  ? '99+'
                                  : '${chat.unreadCount}',
                              style: const TextStyle(fontSize: 10),
                            ),
                          )
                        : null,
                  ),
                  const Divider(height: 1),
                ],
              );
            }),
          if (_telegramChats.length > 30)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _am
                    ? 'የመጀመሪያዎቹ 30 ውይይቶች ብቻ ታይተዋል።'
                    : 'Showing the first 30 conversations.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }

  void _openChat(
    TelegramChat chat, {
    bool autoRead = false,
    bool readLatestOnly = false,
  }) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TelegramChatScreen(
          chat: chat,
          service: _telegramService,
          language: widget.language,
          autoReadOnOpen: autoRead,
          readLatestOnly: readLatestOnly,
        ),
      ),
    );
  }

  Future<TelegramChat?> _chooseChat({
    required List<TelegramChat> chats,
    required String title,
  }) {
    return showDialog<TelegramChat>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: double.maxFinite,
            height: 360,
            child: chats.isEmpty
                ? Center(
                    child: Text(
                      _am ? 'ውይይት አልተገኘም።' : 'No conversations found.',
                    ),
                  )
                : ListView.separated(
                    itemCount: chats.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final chat = chats[index];

                      return ListTile(
                        leading: const CircleAvatar(
                          child: Icon(Icons.person),
                        ),
                        title: Text(
                          chat.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: chat.unreadCount > 0
                            ? Text(
                                _am
                                    ? '${chat.unreadCount} ያልተነበቡ መልዕክቶች'
                                    : '${chat.unreadCount} unread messages',
                              )
                            : null,
                        onTap: () => Navigator.pop(dialogContext, chat),
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(_am ? 'ዝጋ' : 'Close'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _handleChatCommand({
    required bool autoRead,
    bool readLatestOnly = false,
  }) async {
    if (!_telegramConnected) {
      _setStatus(_am
          ? 'እባክዎ መጀመሪያ ቴሌግራምን ያገናኙ።'
          : 'Please connect Telegram first.');
      return;
    }

    if (_telegramChats.isEmpty) {
      await _telegramService.refreshChats();

      if (!mounted) return;

      setState(() {
        _statusMessage = _am
            ? 'የቴሌግራም ውይይቶችን በመጫን ላይ ነው። እንደገና ይሞክሩ።'
            : 'Loading Telegram conversations. Please try again shortly.';
      });
      return;
    }

    final chat = await _chooseChat(
      chats: _telegramChats,
      title: _am ? 'ውይይት ይምረጡ' : 'Choose a conversation',
    );

    if (!mounted || chat == null) return;

    _openChat(
      chat,
      autoRead: autoRead,
      readLatestOnly: readLatestOnly,
    );

    _setStatus(
      autoRead
          ? (_am
              ? '${chat.title} ውይይት እየተከፈተ ነው።'
              : 'Opening ${chat.title} to read messages.')
          : (_am
              ? '${chat.title} ውይይት እየተከፈተ ነው።'
              : 'Opening ${chat.title}.'),
    );
  }

  void _setStatus(String value) {
    if (!mounted) return;
    setState(() {
      _statusMessage = value;
    });
  }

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

  Future<void> _startAmharicRecording() async {
    setState(() {
      _isInitializing = true;
      _usingAmharicBackend = true;
      _recognizedText = '';
      _statusMessage = 'የአማርኛ ድምፅ ስርዓትን በመክፈት ላይ...';
      _localeDebugText = 'Hohe Amharic ONNX backend\n'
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

  Future<void> _stopAmharicRecording() async {
    setState(() {
      _isInitializing = true;
      _isListening = false;
      _statusMessage = 'ድምፁን በመተንተን ላይ...';
    });

    try {
      final transcription = await _amharicSpeechApi.stopAndTranscribe();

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
                        (locale) => '${locale.name} (${locale.localeId})',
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
          _statusMessage = 'No English speech recognition language was found.';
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
            unawaited(_processRecognizedText(result.recognizedWords));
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
      final id = locale.localeId.toLowerCase().replaceAll('_', '-');
      return id == 'en' || id.startsWith('en-');
    }).toList();

    if (matches.isEmpty) return null;

    for (final locale in matches) {
      final id = locale.localeId.toLowerCase().replaceAll('_', '-');
      if (id == 'en-us') return locale;
    }

    return matches.first;
  }

  Future<void> _processRecognizedText(String text) async {
    if (text.trim().isEmpty || !mounted || _isProcessingResult) {
      return;
    }

    _isProcessingResult = true;

    try {
      final result = _commandProcessor.process(text);

      if (result.status == CommandStatus.confirmationRequired) {
        final command = result.command!;

        final confirmed = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) => AlertDialog(
            title: Text(_am ? 'መልዕክት ማረጋገጫ' : 'Confirm message'),
            content: Text(
              _am
                  ? 'ለ${command.recipientName} ይህን መልዕክት መላክ ይፈልጋሉ?\n\n'
                      '${command.messageText}'
                  : 'Send this message to ${command.recipientName}?\n\n'
                      '${command.messageText}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(_am ? 'ይቅር' : 'Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(_am ? 'አረጋግጥ' : 'Confirm'),
              ),
            ],
          ),
        );

        if (!mounted) return;

        final confirmationResult = _commandProcessor.confirmPendingCommand(
          confirmed: confirmed == true,
        );

        _setStatus(
          confirmationResult.status == CommandStatus.ready
              ? (_am
                  ? 'ተረጋግጧል። የመልዕክት መላክ ቀጣይ ደረጃ ነው።'
                  : 'Confirmed. Actual message sending is the next integration step.')
              : (_am ? 'መልዕክት መላኩ ተሰርዟል።' : 'Message cancelled.'),
        );
        return;
      }

      if (!mounted) return;

      switch (result.status) {
        case CommandStatus.unknown:
          _setStatus(
            _am
                ? 'ትእዛዙን አልተረዳሁም። እባክዎ እንደገና ይሞክሩ።'
                : 'I did not understand that command. Please try again.',
          );
          break;

        case CommandStatus.invalid:
          _setStatus(result.message);
          break;

        case CommandStatus.cancelled:
          _setStatus(_am ? 'ትእዛዙ ተሰርዟል።' : 'Command cancelled.');
          break;

        case CommandStatus.confirmationRequired:
          break;

        case CommandStatus.ready:
          await _executeVoiceCommand(result.command!);
          break;
      }
    } finally {
      _isProcessingResult = false;
    }
  }

  Future<void> _executeVoiceCommand(VoiceCommand command) async {
    switch (command.intent) {
      case VoiceIntent.help:
        _setStatus(
          _am
              ? 'የሚገኙ ትእዛዞች፦\n'
                  '• ውይይቶቼን አሳይ\n'
                  '• መልዕክቶቼን አንብብ\n'
                  '• የመጨረሻውን መልዕክት\n'
                  '• ያልተነበቡ መልዕክቶች'
              : 'Available commands:\n'
                  '• Show my chats\n'
                  '• Read messages\n'
                  '• Read last message\n'
                  '• Read unread messages\n'
                  '• Help',
        );
        break;

      case VoiceIntent.listChats:
        await _handleChatCommand(autoRead: false);
        break;

      case VoiceIntent.readMessages:
        await _handleChatCommand(autoRead: true);
        break;

      case VoiceIntent.readLastMessage:
        await _handleChatCommand(
          autoRead: true,
          readLatestOnly: true,
        );
        break;

      case VoiceIntent.readUnreadMessages:
        final unreadChats =
            _telegramChats.where((chat) => chat.unreadCount > 0).toList();

        if (unreadChats.isEmpty) {
          _setStatus(
            _am
                ? 'ያልተነበቡ መልዕክቶች ያላቸው ውይይቶች አልተገኙም።'
                : 'No conversations with unread messages were found.',
          );
        } else {
          _setStatus(
            _am
                ? 'ያልተነበቡ መልዕክቶች ያሉባቸውን ውይይቶች ይምረጡ።'
                : 'Choose a conversation with unread messages.',
          );

          final chat = await _chooseChat(
            chats: unreadChats,
            title: _am
                ? 'ያልተነበቡ መልዕክቶች'
                : 'Unread conversations',
          );

          if (mounted && chat != null) {
            _openChat(chat);
            _setStatus(
              _am
                  ? '${chat.title} ተከፍቷል።'
                  : 'Opened ${chat.title}.',
            );
          }
        }
        break;

      case VoiceIntent.repeat:
        _setStatus(
          _am
              ? 'የመድገም ትእዛዝ ታውቋል።'
              : 'Repeat command recognized.',
        );
        break;

      case VoiceIntent.changeLanguage:
        _setStatus(
          _am
              ? 'ቋንቋውን ለመቀየር ከላይ ያለውን የቋንቋ ምልክት ይጠቀሙ።'
              : 'Use the language button above to change languages.',
        );
        break;

      case VoiceIntent.cancel:
      case VoiceIntent.stop:
        _setStatus(_am ? 'ትእዛዙ ተሰርዟል።' : 'Command stopped or cancelled.');
        break;

      case VoiceIntent.sendMessage:
        _setStatus(
          _am
              ? 'የመልዕክት መላክ በቀጣይ ደረጃ ይጨመራል።'
              : 'Message sending will be connected in the next step.',
        );
        break;

      case VoiceIntent.readChat:
      case VoiceIntent.searchContact:
      case VoiceIntent.searchMessage:
      case VoiceIntent.replyMessage:
      case VoiceIntent.unknown:
        _setStatus(
          _am
              ? 'ይህ ትእዛዝ ገና አልተገናኘም።'
              : 'This command has not been integrated yet.',
        );
        break;
    }
  }

  @override
  void dispose() {
    unawaited(_speech.stop());
    unawaited(_amharicSpeechApi.dispose());
    unawaited(_telegramStatusSubscription?.cancel());
    unawaited(_telegramChatsSubscription?.cancel());
    _telegramService.dispose();
    super.dispose();
  }
}
