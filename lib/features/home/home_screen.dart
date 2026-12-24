import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:speech_to_text/speech_to_text.dart';

import '../../core/localization/app_language.dart';
import '../commands/application/command_processor.dart';
import '../commands/domain/voice_command.dart';
import '../speech/data/amharic_speech_api.dart';
import '../telegram/data/tdlib_service.dart';
import '../telegram/presentation/telegram_chat_screen.dart';
import '../telegram/presentation/telegram_login_screen.dart';

enum _VoiceMatePage { chats, unread, groups, contacts, settings }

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
  final ValueNotifier<AppLanguage> _languageNotifier =
      ValueNotifier<AppLanguage>(AppLanguage.amharic);
  final SpeechToText _speech = SpeechToText();
  final AmharicSpeechApi _amharicSpeechApi = AmharicSpeechApi();
  final CommandProcessor _commandProcessor = CommandProcessor();
  final TdlibService _telegramService = TdlibService();

  static const String _amharicApiUrl =
      String.fromEnvironment('AMHARIC_API_URL');

  final FlutterTts _responseTts = FlutterTts();
  final AudioPlayer _responseAudioPlayer = AudioPlayer();

  StreamSubscription<TdlibAuthStep>? _telegramStatusSubscription;
  StreamSubscription<List<TelegramChat>>? _telegramChatsSubscription;

  List<TelegramChat> _telegramChats = [];
  List<LocaleName> _availableLocales = [];

  bool _speechAvailable = false;
  bool _isListening = false;
  bool _isInitializing = false;
  bool _isProcessingResult = false;
  bool _usingAmharicBackend = false;
  bool _telegramConnected = false;
  bool _awaitingMessageRecipient = false;
  int _lastObservedUnreadTotal = 0;
  int _lastAnnouncedUnreadTotal = 0;
  Timer? _unreadAnnouncementTimer;

  bool _responseEnglishConfigured = false;
  bool _listeningForNavigation = false;
  _VoiceMatePage? _voicePageContext;
  _VoiceMatePage? _pendingNavigationPage;

  String _responseLanguage = 'en';
  String _recognizedText = '';
  String _statusMessage = '';

  Future<void> _responseSpeechFuture = Future<void>.value();

  bool get _am => widget.language == AppLanguage.amharic;

  static final RegExp _responseAmharicPattern = RegExp(
    r'[\u1200-\u137F\u1380-\u139F\u2D80-\u2DDF\uAB00-\uAB2F]+',
  );

  static final RegExp _responseTokenPattern = RegExp(
    r'[\u1200-\u137F\u1380-\u139F\u2D80-\u2DDF\uAB00-\uAB2F]+|'
    r'[A-Za-z0-9]+|'
    r'[^A-Za-z0-9\u1200-\u137F\u1380-\u139F\u2D80-\u2DDF\uAB00-\uAB2F]+',
  );

  // ---------------------------------------------------------------------------
  // INITIALIZATION
  // ---------------------------------------------------------------------------

  @override
  void initState() {
    super.initState();

    _languageNotifier.value = widget.language;
    _responseLanguage = _am ? 'am' : 'en';

    unawaited(_configureResponseTts());

    _telegramConnected =
        _telegramService.currentAuthStep == TdlibAuthStep.ready;

    _telegramChats = _telegramService.currentChats;

    _telegramChatsSubscription = _telegramService.chatsStream.listen((chats) {
      if (!mounted) return;

      final previousUnreadTotal = _lastObservedUnreadTotal;
      final currentUnreadTotal = chats.fold<int>(
        0,
        (total, chat) => total + chat.unreadCount,
      );
      _lastObservedUnreadTotal = currentUnreadTotal;

      setState(() {
        _telegramChats = chats;
      });

      if (currentUnreadTotal == 0) {
        _lastAnnouncedUnreadTotal = 0;
        _unreadAnnouncementTimer?.cancel();
      } else if (_telegramConnected &&
          currentUnreadTotal > previousUnreadTotal &&
          currentUnreadTotal > _lastAnnouncedUnreadTotal) {
        // TDLib can publish several chat updates for one batch. Debounce them
        // so VoiceMate makes one short announcement instead of interrupting
        // the user repeatedly.
        _unreadAnnouncementTimer?.cancel();
        _unreadAnnouncementTimer = Timer(
          const Duration(milliseconds: 1400),
          () {
            if (!mounted) return;
            final latestTotal = _telegramChats.fold<int>(
              0,
              (total, chat) => total + chat.unreadCount,
            );
            if (latestTotal > _lastAnnouncedUnreadTotal) {
              _lastAnnouncedUnreadTotal = latestTotal;
              _announceUnreadMessages();
            }
          },
        );
      }
    });

    _telegramStatusSubscription =
        _telegramService.authStepStream.listen((step) {
      if (!mounted) return;

      setState(() {
        _telegramConnected = step == TdlibAuthStep.ready;

        if (_telegramConnected) {
          _telegramChats = _telegramService.currentChats;
        } else if (step != TdlibAuthStep.initializing) {
          _telegramChats = [];
        }
      });
    });

    unawaited(_initializeTelegram());
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.language != widget.language) {
      _languageNotifier.value = widget.language;
      _responseLanguage = _am ? 'am' : 'en';
    }
  }

  // ---------------------------------------------------------------------------
  // BILINGUAL RESPONSE SPEECH
  // ---------------------------------------------------------------------------

  bool _responseContainsAmharic(String text) {
    return _responseAmharicPattern.hasMatch(text);
  }

  List<MapEntry<bool, String>> _splitResponseByLanguage(String text) {
    final segments = <MapEntry<bool, String>>[];

    bool? currentLanguage;
    final currentText = StringBuffer();

    void finishSegment() {
      final value = currentText.toString().trim();

      if (value.isNotEmpty && currentLanguage != null) {
        segments.add(MapEntry(currentLanguage, value));
      }

      currentText.clear();
    }

    for (final match in _responseTokenPattern.allMatches(text)) {
      final token = match.group(0);

      if (token == null || token.isEmpty) continue;

      final isAmharic = _responseContainsAmharic(token);
      final isEnglish = RegExp(r'[A-Za-z0-9]').hasMatch(token);

      // Keep spaces and punctuation with the current sentence.
      if (!isAmharic && !isEnglish) {
        if (currentLanguage != null) {
          currentText.write(token);
        }
        continue;
      }

      final tokenLanguage = isAmharic;

      if (currentLanguage == null) {
        currentLanguage = tokenLanguage;
        currentText.write(token);
      } else if (currentLanguage == tokenLanguage) {
        currentText.write(token);
      } else {
        finishSegment();
        currentLanguage = tokenLanguage;
        currentText.write(token);
      }
    }

    finishSegment();

    return segments;
  }

  Future<void> _configureResponseTts() async {
    try {
      await _responseTts.awaitSpeakCompletion(true);
      await _responseTts.setSpeechRate(0.45);
      await _responseTts.setVolume(1.0);
      await _responseTts.setPitch(1.0);

      await _selectResponseEnglishVoice();
      if (mounted) {
        await _speakResponse(
          _am
              ? 'ሰላም፣ ወደ ቮይስሜት እንኳን በደህና መጡ። ትልቁ ማይክሮፎን በማያ መካከል ነው። አንድ ጊዜ ይንኩ፣ ትእዛዝዎን ይናገሩ፣ ሲጨርሱ እንደገና ይንኩ። ውይይቶቼን ክፈት፣ ያልተነበቡ መልዕክቶችን አንብብ፣ ቡድኖችን ክፈት ወይም ቅንብሮችን ክፈት ማለት ይችላሉ።'
              : 'Hello, welcome back to VoiceMate. The large microphone button is in the center of the screen. Tap it once, speak your command, then tap it again to finish. You can also say open my chats, read my unread messages, open groups, or open settings, or use the Quick Access buttons.',
        );
      }
    } catch (error) {
      debugPrint('VOICEMATE RESPONSE TTS SETUP ERROR: $error');
    }
  }

  Future<void> _selectResponseEnglishVoice() async {
    if (_responseEnglishConfigured) return;

    const preferredLocales = ['en-US', 'en-GB', 'en'];

    for (final locale in preferredLocales) {
      try {
        final available = await _responseTts.isLanguageAvailable(locale);

        if (available == true) {
          await _responseTts.setLanguage(locale);
          _responseEnglishConfigured = true;

          debugPrint(
            'VOICEMATE RESPONSE TTS: English voice $locale',
          );
          return;
        }
      } catch (error) {
        debugPrint(
          'VOICEMATE RESPONSE TTS: Could not select $locale: $error',
        );
      }
    }

    debugPrint(
      'VOICEMATE RESPONSE TTS: No preferred English voice found.',
    );
  }

  Future<void> _speakResponseAmharic(String text) async {
    if (_amharicApiUrl.isEmpty) {
      debugPrint(
        'VOICEMATE RESPONSE TTS: AMHARIC_API_URL is not configured.',
      );
      return;
    }

    final baseUrl = _amharicApiUrl.replaceAll(RegExp(r'/$'), '');
    final uri = Uri.parse('$baseUrl/synthesize');

    final response = await http
        .post(
          uri,
          headers: {
            'Content-Type': 'application/json; charset=utf-8',
            'Accept': 'audio/mpeg',
          },
          body: utf8.encode(jsonEncode({'text': text})),
        )
        .timeout(const Duration(seconds: 60));

    if (response.statusCode != 200) {
      String errorMessage = response.body;

      try {
        final decoded = jsonDecode(response.body);

        if (decoded is Map && decoded['detail'] != null) {
          errorMessage = decoded['detail'].toString();
        }
      } catch (_) {
        // Keep the original response body.
      }

      throw Exception(
        'Amharic TTS failed (${response.statusCode}): $errorMessage',
      );
    }

    final completion = _responseAudioPlayer.onPlayerComplete.first;

    await _responseAudioPlayer.play(
      BytesSource(response.bodyBytes),
    );

    await completion;
  }

  Future<void> _speakResponse(String text) async {
    final trimmedText = text.trim();

    if (trimmedText.isEmpty) return;

    try {
      await _responseTts.stop();
      await _responseAudioPlayer.stop();

      final segments = _splitResponseByLanguage(trimmedText);

      if (segments.isEmpty) return;

      debugPrint(
        'VOICEMATE RESPONSE TTS: ${segments.length} language segment(s)',
      );

      for (final segment in segments) {
        if (!mounted) return;

        final isAmharic = segment.key;
        final segmentText = segment.value;

        debugPrint(
          'VOICEMATE RESPONSE TTS: '
          '${isAmharic ? "Amharic" : "English"}: $segmentText',
        );

        if (isAmharic) {
          await _speakResponseAmharic(segmentText);
        } else {
          await _selectResponseEnglishVoice();
          await _responseTts.speak(segmentText);
        }
      }
    } catch (error) {
      debugPrint('VOICEMATE RESPONSE SPEECH ERROR: $error');
    }
  }

  // ---------------------------------------------------------------------------
  // TELEGRAM INITIALIZATION
  // ---------------------------------------------------------------------------

  Future<void> _initializeTelegram() async {
    try {
      await _telegramService.start();
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _telegramConnected = false;
        _statusMessage = 'Telegram initialization failed: $error';
      });
    }
  }

  Future<bool> _handleLanguageChangeCommand(String spokenText) async {
    // Normalize spacing and punctuation because ASR may return the Amharic
    // phrase with slightly different spacing or punctuation.
    final value = spokenText.toLowerCase().trim();
    final compact = value.replaceAll(RegExp(r'[\s፣።,!.?፡፦]+'), '');

    final hasAmharicWord = compact.contains('አማርኛ');
    final hasEnglishWord =
        compact.contains('እንግሊዘኛ') || compact.contains('እንግሊዝኛ');

    final hasChangeWord = compact.contains('ቀይር') ||
        compact.contains('ቀየር') ||
        compact.contains('ቀይሩ') ||
        compact.contains('ቀይረው') ||
        compact.contains('ቀይርልኝ');

    final wantsAmharic = value.contains('change language to amharic') ||
        value.contains('change the language to amharic') ||
        value.contains('switch to amharic') ||
        value.contains('use amharic') ||
        value.contains('speak amharic') ||
        (hasAmharicWord && (hasChangeWord || compact.contains('ወደ')));

    final wantsEnglish = value.contains('change language to english') ||
        value.contains('change the language to english') ||
        value.contains('switch to english') ||
        value.contains('use english') ||
        value.contains('speak english') ||
        (hasEnglishWord && (hasChangeWord || compact.contains('ወደ')));

    if (!wantsAmharic && !wantsEnglish) return false;

    final newLanguage =
        wantsAmharic ? AppLanguage.amharic : AppLanguage.english;

    // Update the app first; the parent widget owns the app-wide language.
    _languageNotifier.value = newLanguage;
    widget.onLanguageChanged(newLanguage);
    _responseLanguage = wantsAmharic ? 'am' : 'en';

    _listeningForNavigation = false;
    _pendingNavigationPage = null;

    _setStatus(
      wantsAmharic ? 'ቋንቋው ወደ አማርኛ ተቀይሯል።' : 'Language changed to English.',
    );
    return true;
  }

  Widget _buildLanguageSelector() {
    return Semantics(
      container: true,
      label: _am ? 'የመተግበሪያ ቋንቋ ይምረጡ' : 'Choose app language',
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 12,
        children: [
          ChoiceChip(
            label: const Text('አማርኛ'),
            selected: _am,
            onSelected: (_) {
              if (_am) return;
              _languageNotifier.value = AppLanguage.amharic;
              widget.onLanguageChanged(AppLanguage.amharic);
              _responseLanguage = 'am';
              _setStatus('ቋንቋው ወደ አማርኛ ተቀይሯል።');
            },
          ),
          ChoiceChip(
            label: const Text('English'),
            selected: !_am,
            onSelected: (_) {
              if (!_am) return;
              _languageNotifier.value = AppLanguage.english;
              widget.onLanguageChanged(AppLanguage.english);
              _responseLanguage = 'en';
              _setStatus('Language changed to English.');
            },
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // HOME SCREEN UI
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    const backgroundColor = Color(0xFF080F20);
    const mutedColor = Color(0xFF9EACC5);
    const primaryColor = Color(0xFF586BFF);

    final micLabel = _isListening
        ? (_am ? 'ማዳመጥ አቁም' : 'Tap to stop listening')
        : (_am ? 'ለመናገር ይንኩ' : 'Tap to speak');

    return Scaffold(
      backgroundColor: backgroundColor,
      appBar: AppBar(
        backgroundColor: backgroundColor,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: true,
        title: const Text(
          'VoiceMate',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 21),
        ),
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF101B32), backgroundColor],
          ),
        ),
        child: SafeArea(
          // The Home screen acts as a large voice-activation surface. Child
          // controls such as the Quick Access chips and language chips keep
          // their own tap handlers and therefore do not start the microphone.
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _isInitializing ? null : _toggleListening,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 28, 24, 30),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildLanguageSelector(),
                      const SizedBox(height: 12),
                      _buildQuickAccess(),
                      const SizedBox(height: 20),
                      Text(
                        _am ? 'ሰላም!' : 'Hello!',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 32,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _am
                            ? 'ዛሬ በድምፅዎ ምን ላግዝዎ?'
                            : 'What would you like me to help you with?',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: mutedColor, fontSize: 16),
                      ),
                      const Spacer(),
                      Center(
                        child: Semantics(
                          button: true,
                          enabled: !_isInitializing,
                          label: micLabel,
                          hint: _am
                              ? 'ትልቁ ማይክሮፎን በማያ መካከል ነው። ይንኩ፣ ይናገሩ፣ ሲጨርሱ እንደገና ይንኩ።'
                              : 'The large microphone is in the center. Tap once to speak and tap again to finish.',
                          child: GestureDetector(
                            excludeFromSemantics: true,
                            onTap: _isInitializing ? null : _toggleListening,
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 250),
                              width: 190,
                              height: 190,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: _isListening
                                      ? const [
                                          Color(0xFFFF626D),
                                          Color(0xFFE73555)
                                        ]
                                      : const [
                                          Color(0xFF5368FF),
                                          Color(0xFF7049E9)
                                        ],
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: (_isListening
                                            ? const Color(0xFFFF5268)
                                            : primaryColor)
                                        .withValues(alpha: 0.42),
                                    blurRadius: _isListening ? 40 : 34,
                                    spreadRadius: 6,
                                  ),
                                ],
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.24),
                                  width: 4,
                                ),
                              ),
                              child: Center(
                                child: _isInitializing
                                    ? const SizedBox(
                                        width: 48,
                                        height: 48,
                                        child: CircularProgressIndicator(
                                          color: Colors.white,
                                          strokeWidth: 3,
                                        ),
                                      )
                                    : Icon(
                                        _isListening
                                            ? Icons.stop_rounded
                                            : Icons.mic_rounded,
                                        color: Colors.white,
                                        size: 84,
                                      ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 22),
                      Text(
                        _isInitializing
                            ? (_am ? 'በመዘጋጀት ላይ...' : 'Getting ready...')
                            : _isListening
                                ? (_am ? 'እያዳመጥኩ ነው...' : 'Listening...')
                                : micLabel,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _isListening
                            ? (_am ? 'ትእዛዝዎን ይናገሩ።' : 'Speak your request now.')
                            : (_am
                                ? 'ውይይቶችን፣ መልዕክቶችን ወይም ቅንብሮችን በድምፅ ይቆጣጠሩ።'
                                : 'Control chats, messages, and settings with your voice.'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: mutedColor, fontSize: 13),
                      ),
                      const SizedBox(height: 28),
                      _buildSuggestionCard(),
                      if (_statusMessage.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            _statusMessage,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                      if (_recognizedText.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Semantics(
                          label: _am ? 'የታወቀው ንግግር' : 'Recognized speech',
                          child: Text(
                            _recognizedText,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: mutedColor,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                      const Spacer(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // VOICEMATE SUGGESTIONS AND PAGE NAVIGATION
  // ---------------------------------------------------------------------------

  Widget _buildQuickAccess() {
    final items = <({
      _VoiceMatePage page,
      String label,
      String amharicLabel,
      IconData icon,
    })>[
      (
        page: _VoiceMatePage.chats,
        label: 'Chats',
        amharicLabel: 'ውይይቶች',
        icon: Icons.chat_bubble_outline_rounded,
      ),
      (
        page: _VoiceMatePage.unread,
        label: 'Unread',
        amharicLabel: 'ያልተነበቡ',
        icon: Icons.mark_chat_unread_outlined,
      ),
      (
        page: _VoiceMatePage.groups,
        label: 'Groups',
        amharicLabel: 'ቡድኖች',
        icon: Icons.groups_outlined,
      ),
      (
        page: _VoiceMatePage.contacts,
        label: 'Contacts',
        amharicLabel: 'እውቂያዎች',
        icon: Icons.contacts_outlined,
      ),
      (
        page: _VoiceMatePage.settings,
        label: 'Settings',
        amharicLabel: 'ቅንብሮች',
        icon: Icons.settings_outlined,
      ),
    ];

    return Semantics(
      container: true,
      label: _am ? 'ፈጣን መዳረሻ ገጾች' : 'Quick access pages',
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: items.map((item) {
          final label = _am ? item.amharicLabel : item.label;
          return ActionChip(
            avatar: Icon(
              item.icon,
              size: 18,
              color: const Color(0xFFB9C5FF),
            ),
            label: Text(label),
            labelStyle: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
            backgroundColor: const Color(0xFF243655),
            side: BorderSide(
              color: const Color(0xFF8293FF).withValues(alpha: 0.35),
            ),
            materialTapTargetSize: MaterialTapTargetSize.padded,
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 10),
            onPressed: () => _openCollectionPage(item.page),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildSuggestionCard() {
    final unreadCount =
        _telegramChats.where((chat) => chat.unreadCount > 0).length;
    final hasUnread = _telegramConnected && unreadCount > 0;

    if (hasUnread) {
      _pendingNavigationPage ??= _VoiceMatePage.unread;
    }

    final String title;
    final String message;

    if (!_telegramConnected) {
      title = _am ? 'የቴሌግራም ግንኙነት' : 'Connect Telegram';
      message = _am
          ? 'ቴሌግራምን ለማገናኘት “ቴሌግራምን አገናኝ” ይበሉ።'
          : 'Say “Connect Telegram” to link your account.';
    } else if (hasUnread) {
      title = _am ? 'አዲስ መልዕክቶች አሉዎት' : 'A suggestion for you';
      message = _am
          ? '$unreadCount ያልተነበቡ ውይይቶች አሉ። ለመክፈት “አዎ” ይበሉ።'
          : 'You have $unreadCount unread conversations. Say “yes” to open them.';
    } else {
      title = _am ? 'VoiceMate ይረዳዎታል' : 'Try a voice command';
      message = _am
          ? '“ውይይቶቼን ክፈት” ወይም “ቅንብሮችን ክፈት” ይበሉ።'
          : 'Say “Open my chats”, “Read messages”, or “Open settings”.';
    }

    return Semantics(
      liveRegion: true,
      container: true,
      label: '$title. $message',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        decoration: BoxDecoration(
          color: const Color(0xFF1B2B49),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: const Color(0xFF6478FF).withValues(alpha: 0.30),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            const Icon(
              Icons.auto_awesome_rounded,
              color: Color(0xFFB6A2FF),
              size: 23,
            ),
            const SizedBox(height: 9),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
                fontSize: 15,
              ),
            ),
            const SizedBox(height: 7),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Color(0xFFB8C5DC),
                fontSize: 13,
                height: 1.45,
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _pageTitle(_VoiceMatePage page) {
    switch (page) {
      case _VoiceMatePage.chats:
        return _am ? 'ውይይቶች' : 'Chats';
      case _VoiceMatePage.unread:
        return _am ? 'ያልተነበቡ መልዕክቶች' : 'Unread Messages';
      case _VoiceMatePage.groups:
        return _am ? 'ቡድኖች' : 'Groups';
      case _VoiceMatePage.contacts:
        return _am ? 'እውቂያዎች' : 'Contacts';
      case _VoiceMatePage.settings:
        return _am ? 'ቅንብሮች' : 'Settings';
    }
  }

  /// Extracts a person's name from direct chat-opening commands before
  /// page navigation is considered. This prevents the word "chat" / "ቻት"
  /// from sending a named-chat request to the Chats list page.
  String? _extractNamedChatQuery(String spokenText) {
    final value = spokenText
        .toLowerCase()
        .replaceAll('’', "'")
        .replaceAll(RegExp(r'[፣።፡፦,!.?;:]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    if (value.isEmpty) return null;

    final englishPatterns = <RegExp>[
      RegExp(
          r"^(?:please\s+)?read\s+(?:the\s+)?latest\s+message\s+in\s+(?:the\s+)?(.+)$"),
      RegExp(r"^(?:please\s+)?read\s+latest\s+message\s+from\s+(.+)$"),
      RegExp(r"^(?:please\s+)?read\s+(.+?)['’]s\s+latest\s+message$"),
      RegExp(r"^(?:please\s+)?open\s+(?:the\s+)?chat\s+with\s+(.+)$"),
      RegExp(r"^(?:please\s+)?open\s+(.+?)['’]s\s+(?:chat|conversation)$"),
      RegExp(r"^(?:please\s+)?open\s+(.+?)\s+(?:chat|conversation)$"),
      RegExp(r"^(?:please\s+)?open\s+(?:the\s+)?conversation\s+with\s+(.+)$"),
      RegExp(r"^(?:please\s+)?read\s+(.+?)['’]s\s+(?:chat|conversation)$"),
    ];

    for (final pattern in englishPatterns) {
      final match = pattern.firstMatch(value);
      if (match == null) continue;
      final name =
          (match.group(1) ?? '').trim().replaceAll("'", '').replaceAll('"', '');
      if (name.isNotEmpty &&
          !['my chats', 'my chat', 'chats', 'messages', 'unread messages']
              .contains(name)) {
        return name;
      }
    }

    // Amharic patterns such as:
    //   የማርን ቻት ክፈት
    //   የAsterን ውይይት ክፈት
    //   የማር ቻት አንብብ
    final amharicMatch = RegExp(
          r'^የ(.+?)\s*(?:ቻት|ቻቶች|ውይይት|መልዕክት)\s*(?:ክፈት|ክፈቺ|ክፈቱ|አንብብ|አሳይ)$',
        ).firstMatch(value) ??
        RegExp(r'^የ(.+?)ን?\s*የመጨረሻውን\s*መልዕክት\s*አንብብ$').firstMatch(value);

    if (amharicMatch != null) {
      var name = (amharicMatch.group(1) ?? '').trim();
      // The suffix ን is the Amharic object marker in "የማርን".
      name = name.replaceFirst(RegExp(r'ን$'), '').trim();
      // Do not mistake a generic group-message command for a person's name.
      if (['ቡድን', 'ቡድኖች', 'ግሩፕ'].contains(name)) return null;
      if (name.isNotEmpty) return name;
    }

    return null;
  }

  /// Contacts-page search phrases are intentionally separate from message
  /// reading phrases. Examples: "find Aster", "find contact named Aster",
  /// "search for contact Aster", and their Amharic equivalents.
  String? _extractContactSearchQuery(String spokenText) {
    final value = spokenText
        .toLowerCase()
        .replaceAll('’', "'")
        .replaceAll(RegExp(r'[፣።፡፦,!.?;:]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (value.isEmpty) return null;

    final englishPatterns = <RegExp>[
      RegExp(
          r'^(?:please\s+)?find\s+(?:the\s+)?contact\s+(?:named\s+|called\s+)?(.+)$'),
      RegExp(r'^(?:please\s+)?find\s+(?:a\s+)?contact\s+named\s+(.+)$'),
      RegExp(r'^(?:please\s+)?find\s+(.+)$'),
      RegExp(
          r'^(?:please\s+)?search\s+(?:for\s+)?(?:the\s+)?contact\s+(?:named\s+|called\s+)?(.+)$'),
      RegExp(r'^(?:please\s+)?search\s+(?:for\s+)?(.+)$'),
      RegExp(r'^(?:please\s+)?look\s+for\s+(?:the\s+)?(?:contact\s+)?(.+)$'),
      RegExp(r'^(?:please\s+)?locate\s+(?:the\s+)?(?:contact\s+)?(.+)$'),
      RegExp(
          r'^(?:please\s+)?show\s+me\s+(?:the\s+)?contact\s+(?:named\s+)?(.+)$'),
    ];
    for (final pattern in englishPatterns) {
      final match = pattern.firstMatch(value);
      final name = match?.group(1)?.trim();
      if (name != null &&
          name.isNotEmpty &&
          !['contacts', 'my contacts', 'contact', 'a contact'].contains(name)) {
        return name.replaceAll(RegExp(r"['’]s$"), '').trim();
      }
    }

    final amharicPatterns = <RegExp>[
      RegExp(r'^(.+?)ን?\s*(?:የሚባል\s*)?እውቂያ\s*(?:ፈልግ|አግኝ|ፈልጊ)$'),
      RegExp(r'^የ(.+?)\s*እውቂያ\s*(?:ፈልግ|አግኝ)$'),
      RegExp(r'^እውቂያ\s*(?:የሚባል\s*)?(.+?)\s*(?:ፈልግ|አግኝ)$'),
      RegExp(r'^እውቂያ(?:ውን)?\s*ፈልግ\s+(.+)$'),
      RegExp(r'^(.+?)ን?\s*(?:ፈልግ|አግኝ)$'),
      RegExp(r'^(.+?)\s*የሚባል\s*እውቂያ\s*(?:ፈልግ|አግኝ)$'),
    ];
    for (final pattern in amharicPatterns) {
      final match = pattern.firstMatch(value);
      var name = match?.group(1)?.trim() ?? '';
      name = name.replaceFirst(RegExp(r'^የ'), '').trim();
      name = name.replaceFirst(RegExp(r'ን$'), '').trim();
      if (name.isNotEmpty &&
          !['እውቂያ', 'እውቂያዎች', 'ኮንታክት', 'ኮንታክቶች'].contains(name)) {
        return name;
      }
    }
    return null;
  }

  bool _isListContactsCommand(String spokenText) {
    final normalized = spokenText
        .toLowerCase()
        .replaceAll(RegExp(r'[፣።፡፦,!.?;:]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final compact = normalized.replaceAll(' ', '');
    const english = <String>{
      'list contacts',
      'list my contacts',
      'show contacts',
      'show my contacts',
      'display contacts',
      'display my contacts',
      'my contacts',
      'contacts list',
    };
    return english.contains(normalized) ||
        compact.contains('እውቂያዎቼንዘርዝር') ||
        compact.contains('እውቂያዎቼንአሳይ') ||
        compact.contains('እውቂያዎችንዘርዝር') ||
        compact.contains('እውቂያዎችንአሳይ') ||
        compact.contains('የእኔንእውቂያዎችአሳይ') ||
        compact.contains('ኮንታክቶቼንዘርዝር');
  }

  Future<void> _handleListContacts() async {
    if (!_telegramConnected) {
      _showConnectFirstMessage();
      return;
    }
    try {
      await _telegramService.refreshChats();
      if (!mounted) return;
      setState(() => _telegramChats = _telegramService.currentChats);
    } catch (error) {
      _setStatus(_am ? 'እውቂያዎችን ማደስ አልተቻለም።' : 'Could not refresh contacts.');
      return;
    }

    final contacts = _chatsForPage(_VoiceMatePage.contacts);
    if (contacts.isEmpty) {
      _setStatus(_am ? 'ምንም እውቂያ አልተገኘም።' : 'No contacts were found.');
      return;
    }
    final names = contacts
        .map((chat) => chat.title.trim())
        .where((name) => name.isNotEmpty)
        .toList();
    final announcement = _am
        ? '${names.length} እውቂያዎች አሉዎት። ${names.join('፣ ')}። አንዱን ለመክፈት እውቂያ ፈልግ ከዚያ ስሙን ይናገሩ።'
        : 'You have ${names.length} contacts: ${names.join(', ')}. To open one, say find contact followed by the contact name.';
    _setStatus(announcement);
  }

  Future<void> _handleFindContact(String spokenName) async {
    if (!_telegramConnected) {
      _showConnectFirstMessage();
      return;
    }
    if (_telegramChats.isEmpty) {
      try {
        await _telegramService.refreshChats();
        if (!mounted) return;
        setState(() => _telegramChats = _telegramService.currentChats);
      } catch (error) {
        _setStatus(_am ? 'እውቂያዎችን ማደስ አልተቻለም።' : 'Could not refresh contacts.');
        return;
      }
    }

    final contacts =
        _telegramChats.where((chat) => !_isGroupChat(chat)).toList();
    final query = spokenName.trim().toLowerCase();
    final matches = contacts.where((chat) {
      final title = chat.title.trim().toLowerCase();
      return title == query || title.contains(query) || query.contains(title);
    }).toList();

    if (matches.isEmpty) {
      _setStatus(_am
          ? '$spokenName የሚባል እውቂያ አልተገኘም። ሌላ ስም ይሞክሩ።'
          : 'I could not find a contact named $spokenName. Try another name.');
      return;
    }

    TelegramChat? selected;
    final exact = matches
        .where((chat) => chat.title.trim().toLowerCase() == query)
        .toList();
    if (exact.length == 1) {
      selected = exact.first;
    } else if (matches.length == 1) {
      selected = matches.first;
    } else {
      selected = await _chooseChat(
        chats: matches,
        title: _am ? 'የትኛውን እውቂያ ይፈልጋሉ?' : 'Which contact did you mean?',
      );
    }
    if (!mounted || selected == null) return;

    _setStatus(_am
        ? '${selected.title} ተገኝቷል። ውይይቱን እከፍታለሁ።'
        : 'Found ${selected.title}. Opening the conversation.');
    await _responseSpeechFuture;
    if (!mounted) return;
    _openChat(selected, autoRead: true, readLatestOnly: true);
  }

  bool _isReadUnreadCommand(String spokenText) {
    final normalized = spokenText
        .toLowerCase()
        .trim()
        .replaceAll(RegExp(r'[፣።፡፦,!.?;:]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ');
    final compact = normalized.replaceAll(' ', '');

    const englishPhrases = <String>[
      'read new message',
      'read my new message',
      'read unread message',
      'read my unread message',
      'read notification',
      'check my message',
      'check notification',
      'any unread message',
      'any new message',
      'do i have any new message',
      'tell me if i have message',
      "what's new",
      'whats new',
    ];
    if (englishPhrases.any(normalized.contains)) return true;

    return compact.contains('አዲስመልዕክት') ||
        compact.contains('አዲስመልእክት') ||
        compact.contains('ያልተነበቡ') ||
        compact.contains('ያልተነበበ') ||
        compact.contains('ማሳወቂያ') ||
        compact.contains('መልዕክቶቼንፈትሽ');
  }

  Future<void> _announceUnreadMessages() async {
    if (!mounted || !_telegramConnected) return;
    final count = _telegramChats.fold<int>(
      0,
      (total, chat) => total + chat.unreadCount,
    );
    if (count <= 0) return;

    _pendingNavigationPage ??= _VoiceMatePage.unread;
    await _speakResponse(_am
        ? 'አዲስ መልዕክቶች አሉዎት። እነሱን ከፍቼ ለማንበብ አዎ ይበሉ።'
        : 'You have new messages. Say yes and I will open and read them.');
  }

  Future<void> _readAllUnreadMessages() async {
    if (!_telegramConnected) {
      _showConnectFirstMessage();
      return;
    }

    _setStatus(
      _am ? 'አዲስ መልዕክቶችዎን በመፈለግ ላይ...' : 'Checking your new notifications...',
    );

    try {
      await _telegramService.refreshChats();
      if (!mounted) return;
      setState(() {
        _telegramChats = _telegramService.currentChats;
      });

      final messages = await _telegramService.getUnreadMessages();
      if (!mounted) return;

      if (messages.isEmpty) {
        _setStatus(_am
            ? 'አዲስ ወይም ያልተነበቡ መልዕክቶች የሉዎትም።'
            : 'You have no new unread messages.');
        return;
      }

      // Keep messages grouped by contact while preserving their chronological
      // order. Each contact is opened once; all of that contact's notifications
      // are handled one at a time in the chat screen.
      final grouped = <int, List<TelegramMessage>>{};
      for (final message in messages) {
        if (message.isOutgoing) continue;
        grouped.putIfAbsent(message.chatId, () => <TelegramMessage>[]);
        grouped[message.chatId]!.add(message);
      }

      if (grouped.isEmpty) {
        _setStatus(
            _am ? 'አዲስ የገቢ መልዕክት የለም።' : 'There are no new incoming messages.');
        return;
      }

      final totalMessages = grouped.values.fold<int>(
        0,
        (total, batch) => total + batch.length,
      );
      final intro = _am
          ? '$totalMessages አዲስ መልዕክቶች ከ ${grouped.length} እውቂያዎች ደርሰዋል። እያንዳንዱን በተራ እነብባለሁ።'
          : 'You have $totalMessages new messages from ${grouped.length} contacts. I will read them one contact at a time.';
      _setStatus(intro);
      await _responseSpeechFuture;

      var stoppedEarly = false;
      for (final entry in grouped.entries) {
        if (!mounted) return;
        final matchingChats =
            _telegramChats.where((item) => item.id == entry.key).toList();
        if (matchingChats.isEmpty) continue;
        final chat = matchingChats.first;

        final opening = _am
            ? '${chat.title} ጋር ያለውን ውይይት እከፍታለሁ። ${entry.value.length} አዲስ መልዕክቶች አሉ።'
            : 'Opening ${chat.title}. There ${entry.value.length == 1 ? 'is' : 'are'} ${entry.value.length} new ${entry.value.length == 1 ? 'message' : 'messages'}.';
        _setStatus(opening);
        await _responseSpeechFuture;
        if (!mounted) return;

        final completed = await Navigator.of(context).push<bool>(
          MaterialPageRoute<bool>(
            builder: (_) => TelegramChatScreen(
              chat: chat,
              service: _telegramService,
              language: widget.language,
              autoReadOnOpen: true,
              notificationMode: true,
              notificationMessages:
                  List<TelegramMessage>.unmodifiable(entry.value),
            ),
          ),
        );
        if (!mounted) return;
        if (completed != true) {
          stoppedEarly = true;
          break;
        }

        // TDLib publishes updateChatReadInbox after viewMessages. Refresh the
        // local list so messages already read disappear from Unread Messages.
        await _telegramService.refreshChats();
        if (!mounted) return;
        setState(() {
          _telegramChats = _telegramService.currentChats;
        });
      }

      if (!mounted) return;
      _setStatus(stoppedEarly
          ? (_am ? 'የማሳወቂያ ንባቡን አቁመዋል።' : 'Notification review stopped.')
          : (_am
              ? 'ሁሉም አዲስ መልዕክቶች ተነብበዋል።'
              : 'You have finished reviewing your new notifications.'));
    } catch (error) {
      if (!mounted) return;
      _setStatus(_am
          ? 'አዲስ መልዕክቶችን ማንበብ አልተቻለም።'
          : 'I could not process your new notifications. Please try again.');
      debugPrint('VOICEMATE unread-message error: $error');
    }
  }

  String _emptyPageMessage(_VoiceMatePage page) {
    switch (page) {
      case _VoiceMatePage.chats:
        return _am ? 'ውይይት የለዎትም።' : 'You have no chats.';
      case _VoiceMatePage.unread:
        return _am ? 'አዲስ መልዕክት የለም።' : 'You have no unread messages.';
      case _VoiceMatePage.groups:
        return _am ? 'ምንም ቡድን የለዎትም።' : 'You have no groups.';
      case _VoiceMatePage.contacts:
        return _am ? 'ምንም እውቂያ አልተገኘም።' : 'You have no contacts.';
      case _VoiceMatePage.settings:
        return '';
    }
  }

  Future<void> _openCollectionPage(_VoiceMatePage page) async {
    if (page == _VoiceMatePage.settings) {
      _openSettingsPage();
      return;
    }

    if (!_telegramConnected) {
      _showConnectFirstMessage();
      return;
    }

    try {
      if (_telegramChats.isEmpty) {
        await _telegramService.refreshChats();
        if (!mounted) return;
        setState(() => _telegramChats = _telegramService.currentChats);
      }

      final List<TelegramChat> pageChats;
      switch (page) {
        case _VoiceMatePage.chats:
          pageChats = List<TelegramChat>.from(_telegramChats);
          break;
        case _VoiceMatePage.unread:
          pageChats =
              _telegramChats.where((chat) => chat.unreadCount > 0).toList();
          break;
        case _VoiceMatePage.groups:
          pageChats = _telegramChats.where(_isGroupChat).toList();
          break;
        case _VoiceMatePage.contacts:
          pageChats =
              _telegramChats.where((chat) => !_isGroupChat(chat)).toList();
          break;
        case _VoiceMatePage.settings:
          _openSettingsPage();
          return;
      }

      if (!mounted) return;
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => _VoiceMateChatListPage(
            title: _pageTitle(page),
            chats: pageChats,
            language: widget.language,
            emptyMessage: page == _VoiceMatePage.unread
                ? (_am ? 'ያልተነበቡ መልዕክቶች የሉም።' : 'You are all caught up.')
                : page == _VoiceMatePage.groups
                    ? (_am
                        ? 'ቡድኖች አልተገኙም።'
                        : 'No groups were found in the loaded chats.')
                    : (_am ? 'ውይይቶች አልተገኙም።' : 'No conversations found.'),
            onChatSelected: (chat) =>
                _openChat(chat, autoRead: true, readLatestOnly: true),
            onMicPressed: () => _beginPageVoiceNavigation(page: page),
            onPageOpened: () => _announcePageVoiceNavigation(page),
            onRefresh: () async {
              await _telegramService.refreshChats();
              if (mounted) {
                setState(() => _telegramChats = _telegramService.currentChats);
              }
            },
          ),
        ),
      );

      if (pageChats.isEmpty) {
        _setStatus(_emptyPageMessage(page));
      }
    } catch (error) {
      _setStatus(_am
          ? 'ገጹን መክፈት አልተቻለም። $error'
          : 'Could not open ${_pageTitle(page)}. $error');
    }
  }

  bool _isGroupChat(TelegramChat chat) {
    final raw = jsonEncode(chat.rawData).toLowerCase();
    return raw.contains('chattypebasicgroup') ||
        raw.contains('chattypesupergroup') ||
        raw.contains('basicgroup') ||
        raw.contains('supergroup');
  }

  void _openSettingsPage() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _VoiceMateSettingsPage(
          languageNotifier: _languageNotifier,
          onLanguageChanged: (language) {
            _languageNotifier.value = language;
            widget.onLanguageChanged(language);
          },
          onMicPressed: () =>
              _beginPageVoiceNavigation(page: _VoiceMatePage.settings),
        ),
      ),
    );
    Future<void>.delayed(const Duration(milliseconds: 450), () {
      if (mounted) _announcePageVoiceNavigation(_VoiceMatePage.settings);
    });
  }

  String _pageVoicePrompt(_VoiceMatePage page) {
    switch (page) {
      case _VoiceMatePage.chats:
        return _am
            ? 'ውይይቶች ገጽ ላይ ነዎት። የሰውን ስም ከዚያ ቻት ክፈት ይበሉ፣ ወይም የመጨረሻውን መልዕክት አንብብ፣ ያልተነበቡን አንብብ፣ ውይይቶቼን አሳይ ወይም እርዳታ ይበሉ።'
            : 'You are on Chats. Say open [contact name] chat, read the latest message, read unread messages, show my chats, or help.';
      case _VoiceMatePage.unread:
        return _am
            ? 'ያልተነበቡ መልዕክቶች ገጽ ላይ ነዎት። አዲስ ወይም ያልተነበቡ መልዕክቶችን አንብብ፣ ወደ ውይይቶች ሂድ፣ ወደ መነሻ ተመለስ ወይም እርዳታ ይበሉ።'
            : 'You are on Unread Messages. Say read new messages, read unread messages, go to chats, go home, or help.';
      case _VoiceMatePage.groups:
        return _am
            ? 'ቡድኖች ገጽ ላይ ነዎት። ቡድኖቼን ዘርዝር ወይም ቡድኖቼን አሳይ ይበሉ። ቡድን ለመክፈት ስሙን ከዚያ ክፈት ይበሉ፣ ወይም የቡድን መልዕክቶችን አንብብ ይበሉ።'
            : 'You are on Groups. Say list my groups or show my groups. To open one, say open followed by its name. You can also say read group messages to open the most recently active group and read its latest message.';
      case _VoiceMatePage.contacts:
        return _am
            ? 'እውቂያዎች ገጽ ላይ ነዎት። እውቂያ ፈልግ ከዚያ የእውቂያውን ስም ይናገሩ። ወይም እውቂያዎቼን ዘርዝር ይበሉ።'
            : 'You are on Contacts. Say find contact, followed by the real contact name, for example, find contact [name]. You can also say list contacts or show my contacts.';
      case _VoiceMatePage.settings:
        return _am
            ? 'ቅንብሮች ገጽ ላይ ነዎት። ወደ አማርኛ ቀይር፣ ወደ እንግሊዝኛ ቀይር፣ ወይም ወደ መነሻ ተመለስ ይበሉ።'
            : 'You are on Settings. Say switch to Amharic, switch to English, go home, or help.';
    }
  }

  void _announcePageVoiceNavigation(_VoiceMatePage page) {
    final announcement = _am
        ? '${_pageTitle(page)} ገጽ ተከፍቷል። ትልቁ የድምፅ መቆጣጠሪያ ቁልፍ ከታች በቀኝ በኩል ነው። አንድ ጊዜ ይንኩ፣ መመሪያውን ያዳምጡ፣ ትእዛዝዎን ይናገሩ፣ ከዚያ እንደገና ይንኩ።'
        : '${_pageTitle(page)} page opened. The large Voice Navigation button is at the bottom right. You can also tap an open area of this page, away from buttons and list items, to start voice navigation. Tap again to finish.';
    _setStatus(announcement);
  }

  Future<void> _beginPageVoiceNavigation({
    required _VoiceMatePage page,
  }) async {
    if (_isInitializing) return;
    if (_listeningForNavigation &&
        _voicePageContext == page &&
        _recognizedText.trim().isNotEmpty) {
      await _toggleListening();
      return;
    }
    if (_isListening) {
      await _toggleListening();
      return;
    }

    _voicePageContext = page;
    _listeningForNavigation = true;
    _recognizedText = '';
    _setStatus(_pageVoicePrompt(page));
    await _responseSpeechFuture;
    if (!mounted || _isInitializing || _isListening) return;
    await _toggleListening();
  }

  Future<void> _handlePageVoiceCommand(
    _VoiceMatePage page,
    String spokenText,
  ) async {
    final value = spokenText.toLowerCase().trim();
    final compact = value.replaceAll(RegExp(r'[\s፣።፡፦,!.?;:]+'), '');
    if (value.isEmpty) return;

    if (RegExp(r'\b(go )?home\b|\bback\b').hasMatch(value) ||
        compact.contains('መነሻ') ||
        compact.contains('ተመለስ')) {
      Navigator.of(context).popUntil((route) => route.isFirst);
      _setStatus(_am ? 'ወደ መነሻ ገጽ ተመልሰዋል።' : 'Returned to Home.');
      return;
    }

    // The Unread page is for reviewing unread messages only; it must not
    // interpret "open [contact name]" as a page command.
    if (page == _VoiceMatePage.unread) {
      final namedChatQuery = _extractNamedChatQuery(spokenText);
      final simpleOpenMatch =
          RegExp(r'^(?:please\s+)?open\s+(?:the\s+)?(.+)$').firstMatch(value);
      final simpleOpenTarget = simpleOpenMatch?.group(1)?.trim() ?? '';
      final amharicOpenMatch = RegExp(
        r'^(.+?)ን?\s*(?:ቻት|ውይይት)?\s*ክፈት$',
      ).firstMatch(value);
      final amharicOpenTarget = (amharicOpenMatch?.group(1) ?? '')
          .replaceFirst(RegExp(r'ን$'), '')
          .trim();
      final genericOpenTargets = {
        'my chats',
        'chats',
        'my groups',
        'groups',
        'contacts',
        'my contacts',
        'settings',
        'home',
        'unread',
        'unread messages',
        'messages',
      };
      final asksToOpenNamedContact = namedChatQuery != null ||
          (simpleOpenTarget.isNotEmpty &&
              !genericOpenTargets.contains(simpleOpenTarget)) ||
          (amharicOpenTarget.isNotEmpty &&
              !['ቡድን', 'ቡድኖች', 'ውይይቶች', 'ቻቶች', 'እውቂያዎች']
                  .contains(amharicOpenTarget));
      if (asksToOpenNamedContact) {
        _setStatus(_am
            ? 'በዚህ ገጽ ላይ ያልተነበቡ መልዕክቶችን ብቻ ማንበብ ይችላሉ። እውቂያ ለመክፈት ወደ እውቂያዎች ገጽ ይሂዱ።'
            : 'This page is for unread messages. Go to Contacts or Chats to open a named contact.');
        return;
      }
    }

    if (page == _VoiceMatePage.contacts) {
      if (_isListContactsCommand(spokenText)) {
        await _handleListContacts();
        return;
      }
      final contactQuery = _extractContactSearchQuery(spokenText);
      if (contactQuery != null) {
        await _handleFindContact(contactQuery);
        return;
      }
    }

    final namedChatQuery = _extractNamedChatQuery(spokenText);
    if (namedChatQuery != null && page != _VoiceMatePage.unread) {
      await _handleOpenNamedChat(namedChatQuery);
      return;
    }

    if (page == _VoiceMatePage.groups &&
        await _handleGroupsPageCommand(spokenText, allowSimpleName: true)) {
      return;
    }

    if (await _handleNaturalNavigation(value)) return;

    if (value.contains('help') || compact.contains('እርዳታ')) {
      _setStatus(_pageVoicePrompt(page));
      return;
    }

    if (page == _VoiceMatePage.settings) {
      _setStatus(_am
          ? 'ቋንቋን ለመቀየር ወደ አማርኛ ቀይር ወይም ወደ እንግሊዝኛ ቀይር ይበሉ።'
          : 'Say switch to Amharic or switch to English to change the app language.');
      return;
    }

    final wantsLatest = value.contains('latest') ||
        value.contains('last message') ||
        compact.contains('የመጨረሻውንመልዕክት');
    final wantsRead = value.contains('read') ||
        value.contains('open conversation') ||
        value.contains('open group') ||
        compact.contains('አንብብ') ||
        compact.contains('ክፈት');

    if (page == _VoiceMatePage.chats &&
        (value.contains('show my chats') ||
            value.contains('list chats') ||
            compact.contains('ውይይቶቼንአሳይ'))) {
      _setStatus(_am
          ? 'የውይይት ዝርዝሩ ከታች ይታያል። የሚፈልጉትን ሰው ስም ይናገሩ።'
          : 'Your conversations are listed below. Say a contact name to open that chat.');
      return;
    }

    if (page == _VoiceMatePage.chats || page == _VoiceMatePage.contacts) {
      final parsed = _commandProcessor.process(spokenText);
      final command = parsed.command;
      final recipientName = command?.recipientName?.trim();
      if (command?.intent == VoiceIntent.readChat &&
          recipientName != null &&
          recipientName.isNotEmpty) {
        await _handleOpenNamedChat(recipientName);
        return;
      }

      var name = value
          .replaceFirst(
              RegExp(r'^(please\s+)?(open|find|search for|show)\s+'), '')
          .replaceFirst(
              RegExp(r'^(the\s+)?(chat|conversation)\s+(with\s+)?'), '')
          .replaceFirst(RegExp(r'\s*(chat|conversation)$'), '')
          .replaceAll(RegExp(r"'s$"), '')
          .trim();
      if (name.isNotEmpty &&
          !['my chats', 'messages', 'unread messages'].contains(name)) {
        await _handleOpenNamedChat(name);
        return;
      }
    }

    if (wantsLatest || wantsRead) {
      final available = _chatsForPage(page);
      if (available.isEmpty) {
        _setStatus(_am
            ? 'በዚህ ገጽ ላይ ውይይት አልተገኘም።'
            : 'There are no conversations available on this page.');
        return;
      }
      final selected = _mostRecentlyActiveChat(available);
      if (selected == null) return;
      _setStatus(_am
          ? '${selected.title} ውይይት እከፍታለሁ። የመጨረሻውን መልዕክት አነባለሁ።'
          : 'Opening the most recently active conversation, ${selected.title}, and reading its latest message.');
      await _responseSpeechFuture;
      if (!mounted) return;
      _openChat(selected, autoRead: true, readLatestOnly: true);
      return;
    }

    _setStatus(_am
        ? 'ትእዛዙን አልተረዳሁም። እርዳታ ይበሉ።'
        : 'I did not understand that page command. Say help for examples.');
  }

  Future<bool> _handleGroupsPageCommand(
    String spokenText, {
    bool allowSimpleName = false,
  }) async {
    final normalized = spokenText
        .toLowerCase()
        .replaceAll('’', "'")
        .replaceAll(RegExp(r'[፣።፡፦,!.?;:]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final compact = normalized.replaceAll(' ', '');

    final genericRead = normalized.contains('read group messages') ||
        normalized.contains('read group message') ||
        normalized.contains('read the latest group message') ||
        normalized.contains('read latest group message') ||
        normalized == 'read messages' ||
        normalized == 'read latest message' ||
        normalized == 'read latest message in group' ||
        normalized == 'read latest message in the group' ||
        normalized == 'read the latest message in group' ||
        normalized == 'read the latest message in the group' ||
        normalized == 'read group chat' ||
        normalized == 'read the group chat' ||
        compact.contains('የቡድንመልዕክቶችንአንብብ') ||
        compact.contains('የቡድንመልእክቶችንአንብብ') ||
        compact.contains('ቡድንመልዕክትአንብብ') ||
        compact.contains('ቡድንመልእክትአንብብ') ||
        (compact.contains('ቡድን') &&
            compact.contains('የመጨረሻውን') &&
            compact.contains('አንብብ'));

    final listGroups = normalized == 'list my groups' ||
        normalized == 'show my groups' ||
        normalized == 'list groups' ||
        normalized == 'show groups' ||
        normalized == 'display my groups' ||
        compact.contains('ቡድኖቼንዘርዝር') ||
        compact.contains('ቡድኖቼንአሳይ') ||
        compact.contains('የእኔንቡድኖችአሳይ') ||
        compact.contains('ቡድኖችንዘርዝር') ||
        compact.contains('ግሩፖቼንዘርዝር') ||
        compact.contains('ግሩፖቼንአሳይ');

    final groupName = _extractGroupNameFromCommand(
      normalized,
      allowSimpleName: allowSimpleName,
    );
    final genericOpen = normalized == 'open a group' ||
        normalized == 'open group' ||
        normalized == 'open group chat' ||
        normalized == 'open the latest group' ||
        normalized == 'open latest group' ||
        compact == 'ቡድንክፈት' ||
        compact == 'ቡድኖችንክፈት' ||
        compact == 'ቡድንአንብብ';

    if (groupName == null && !genericRead && !genericOpen && !listGroups)
      return false;

    if (!_telegramConnected) {
      _showConnectFirstMessage();
      return true;
    }

    // Refresh first so the "latest group" really means the most recently
    // active group, not an old in-memory chat list.
    try {
      await _telegramService.refreshChats();
      if (!mounted) return true;
      setState(() => _telegramChats = _telegramService.currentChats);
    } catch (error) {
      _setStatus(_am
          ? 'የቡድን ውይይቶችን ማደስ አልተቻለም። $error'
          : 'Could not refresh group conversations. $error');
      return true;
    }

    final groups = _chatsForPage(_VoiceMatePage.groups);
    if (groups.isEmpty) {
      _setStatus(_am ? 'ምንም ቡድን አልተገኘም።' : 'No groups were found.');
      return true;
    }

    if (listGroups) {
      final names = groups.map((chat) => chat.title).toList();
      final announcement = _am
          ? '${names.length} ቡድኖች አሉዎት። ${names.join('፣ ')}።'
          : 'You have ${names.length} groups: ${names.join(', ')}.';
      if (!allowSimpleName) {
        await _openCollectionPage(_VoiceMatePage.groups);
        await Future<void>.delayed(const Duration(milliseconds: 500));
        await _responseSpeechFuture;
        if (!mounted) return true;
      }
      _setStatus(announcement);
      return true;
    }

    final TelegramChat? selected;
    if (groupName != null) {
      selected = _findChatBySpokenName(groupName, groups);
      if (selected == null) {
        _setStatus(_am
            ? '$groupName የሚባል ቡድን አልተገኘም።'
            : 'I could not find a group named $groupName.');
        return true;
      }
    } else {
      selected = _mostRecentlyActiveChat(groups);
    }

    if (selected == null) return true;
    _setStatus(_am
        ? '${selected.title} ቡድን እከፍታለሁ። የመጨረሻውን መልዕክት አነባለሁ።'
        : 'Opening ${selected.title} and reading its latest group message.');
    await _responseSpeechFuture;
    if (!mounted) return true;
    _openChat(selected, autoRead: true, readLatestOnly: true);
    return true;
  }

  String? _extractGroupNameFromCommand(
    String value, {
    bool allowSimpleName = false,
  }) {
    final englishPatterns = <RegExp>[
      RegExp(r"^(?:please\s+)?open\s+(?:the\s+)?group\s+chat\s+(.+?)\s*$"),
      RegExp(r"^(?:please\s+)?(?:open|read)\s+(?:the\s+)?group\s+(.+?)\s*$"),
      RegExp(r"^(?:please\s+)?(?:open|read)\s+(.+?)\s+group\s*$"),
      RegExp(
          r"^(?:please\s+)?read\s+(?:the\s+)?latest\s+message\s+in\s+(?:the\s+)?group\s+(.+?)\s*$"),
      RegExp(r"^(?:please\s+)?open\s+(?:the\s+)?(.+?)\s+group\s+chat\s*$"),
      if (allowSimpleName) ...[
        RegExp(r"^(?:please\s+)?(?:open|find|show)\s+(?:the\s+)?(.+?)\s*$"),
        RegExp(
            r"^(?:please\s+)?(?:open|find|show)\s+(?:my\s+)?group\s+(.+?)\s*$"),
      ],
    ];
    for (final pattern in englishPatterns) {
      final match = pattern.firstMatch(value);
      final name = match?.group(1)?.trim();
      if (name != null &&
          name.isNotEmpty &&
          ![
            'messages',
            'message',
            'chat',
            'group',
            'groups',
            'the group',
            'group messages',
            'my groups',
            'groups page',
            'contacts',
            'chats'
          ].contains(name)) {
        return name;
      }
    }

    final amharic = RegExp(
          r'^የ(.+?)\s*(?:ቡድን|ግሩፕ)\s*(?:ክፈት|አንብብ|አሳይ)$',
        ).firstMatch(value) ??
        (allowSimpleName
            ? RegExp(r'^(.+?)\s*(?:ቡድን|ግሩፕ)?\s*(?:ክፈት|ክፈቺ|አሳይ)$')
                .firstMatch(value)
            : null);
    if (amharic != null) {
      final name = (amharic.group(1) ?? '')
          .trim()
          .replaceFirst(RegExp(r'ን$'), '')
          .trim();
      if (name.isNotEmpty &&
          !['ቡድን', 'ቡድኖች', 'ቡድኖቼን', 'ግሩፕ', 'ግሩፖች', 'ግሩፖቼን'].contains(name)) {
        return name;
      }
    }
    return null;
  }

  TelegramChat? _findChatBySpokenName(
    String spokenName,
    List<TelegramChat> candidates,
  ) {
    final query =
        spokenName.toLowerCase().trim().replaceAll(RegExp(r'\s+'), ' ');
    final exact = candidates.where((chat) =>
        chat.title.toLowerCase().trim().replaceAll(RegExp(r'\s+'), ' ') ==
        query);
    if (exact.isNotEmpty) return exact.first;
    final partial = candidates.where((chat) =>
        chat.title.toLowerCase().contains(query) ||
        query.contains(chat.title.toLowerCase().trim()));
    if (partial.length == 1) return partial.first;
    return null;
  }

  TelegramChat? _mostRecentlyActiveChat(List<TelegramChat> chats) {
    if (chats.isEmpty) return null;
    final sorted = List<TelegramChat>.from(chats);
    if (sorted.every((chat) => _chatActivityTimestamp(chat) <= 0)) {
      // TDLib getChats returns chats in last-activity order.
      return sorted.first;
    }
    sorted.sort((a, b) =>
        _chatActivityTimestamp(b).compareTo(_chatActivityTimestamp(a)));
    return sorted.first;
  }

  int _chatActivityTimestamp(TelegramChat chat) {
    // rawData is already Map<String, dynamic>, so no outer Map type check
    // is needed here.
    final raw = chat.rawData;
    final lastMessage = raw['last_message'] ?? raw['lastMessage'];
    if (lastMessage is Map) {
      final date = lastMessage['date'];
      if (date is num) return date.toInt();
      final message = lastMessage['message'];
      if (message is Map && message['date'] is num) {
        return (message['date'] as num).toInt();
      }
    }
    final directDate = raw['last_message_date'] ?? raw['lastMessageDate'];
    if (directDate is num) return directDate.toInt();
    return 0;
  }

  List<TelegramChat> _chatsForPage(_VoiceMatePage page) {
    switch (page) {
      case _VoiceMatePage.chats:
        return List<TelegramChat>.from(_telegramChats);
      case _VoiceMatePage.unread:
        return _telegramChats.where((chat) => chat.unreadCount > 0).toList();
      case _VoiceMatePage.groups:
        return _telegramChats.where(_isGroupChat).toList();
      case _VoiceMatePage.contacts:
        return _telegramChats.where((chat) => !_isGroupChat(chat)).toList();
      case _VoiceMatePage.settings:
        return const <TelegramChat>[];
    }
  }

  bool _isYes(String value) {
    final v = value.toLowerCase().trim();
    return ['yes', 'yeah', 'yep', 'sure', 'okay', 'ok', 'አዎ', 'እሺ', 'አዎን']
        .any((word) => v == word || v.startsWith('$word '));
  }

  bool _isNo(String value) {
    final v = value.toLowerCase().trim();
    return ['no', 'nope', 'not now', 'cancel', 'አይ', 'አይደለም', 'አይ አመሰግናለሁ']
        .any((word) => v == word || v.startsWith('$word '));
  }

  Future<bool> _handleNaturalNavigation(String spokenText) async {
    final value = spokenText.toLowerCase().trim();
    if (value.isEmpty) return false;

    final normalized = value
        .replaceAll(RegExp(r'[፣።፡፦,!.?;]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final compact = normalized.replaceAll(' ', '');

    final requestsTelegramConnection =
        normalized.contains('connect telegram') ||
            normalized.contains('telegram login') ||
            compact.contains('ቴሌግራምንአገናኝ') ||
            compact.contains('ቴሌግራምአገናኝ');
    if (requestsTelegramConnection) {
      _pendingNavigationPage = null;
      _openTelegramLogin();
      return true;
    }

    if (_pendingNavigationPage != null) {
      final pending = _pendingNavigationPage!;
      if (_isYes(value)) {
        _pendingNavigationPage = null;
        if (pending == _VoiceMatePage.unread) {
          await _readAllUnreadMessages();
        } else {
          await _openCollectionPage(pending);
        }
        return true;
      }
      if (_isNo(value)) {
        _pendingNavigationPage = null;
        _setStatus(
          _am ? 'እሺ፣ ሌላ ምን ልርዳዎ?' : 'Okay. What else can I help with?',
        );
        return true;
      }
      _pendingNavigationPage = null;
    }

    // A named-chat phrase is an action on a person, not a request to open
    // the general Chats page. The main voice handler normally catches it first;
    // keep this guard here too for page-navigation follow-up flows.
    if (_extractNamedChatQuery(spokenText) != null) return false;

    _VoiceMatePage? page;

    // Unread is intentionally checked first. Saying "ያልተነበቡ" keeps
    // the existing behavior: read the unread messages aloud.
    final asksForUnread = RegExp(r'\b(unread|unread messages|new messages)\b')
            .hasMatch(normalized) ||
        [
          'ያልተነበቡ',
          'ያልተነበበ',
          'አዲስመልዕክት',
          'አዲስመልእክት',
          'ማሳወቂያ',
        ].any(compact.contains);

    final asksForGroups =
        RegExp(r'\b(groups?|channels?)\b').hasMatch(normalized) ||
            [
              'ቡድኖች',
              'ቡድን',
              'ግሩፖች',
              'ግሩፕ',
            ].any(compact.contains);

    final asksForContacts =
        RegExp(r'\b(contacts?|people|my contacts)\b').hasMatch(normalized) ||
            [
              'እውቂያዎች',
              'እውቂያ',
              'እውቂያዎቼ',
              'ኮንታክቶች',
              'ኮንታክት',
              'ሰዎች',
            ].any(compact.contains);

    final asksForSettings =
        RegExp(r'\b(settings?|preferences)\b').hasMatch(normalized) ||
            [
              'ቅንብሮች',
              'ቅንብር',
              'ቅንብሮቼ',
              'ማስተካከያዎች',
              'ማስተካከያ',
              'ሴቲንግስ',
              'ሴቲንግ',
            ].any(compact.contains);

    final asksForChats =
        RegExp(r'\b(chats?|conversations?|messages page|my chats)\b')
                .hasMatch(normalized) ||
            [
              'ውይይቶች',
              'ውይይት',
              'ውይይቶቼ',
              'ቻቶች',
              'ቻት',
            ].any(compact.contains);

    if (asksForUnread) {
      page = _VoiceMatePage.unread;
    } else if (asksForGroups) {
      page = _VoiceMatePage.groups;
    } else if (asksForContacts) {
      page = _VoiceMatePage.contacts;
    } else if (asksForSettings) {
      page = _VoiceMatePage.settings;
    } else if (asksForChats) {
      page = _VoiceMatePage.chats;
    }

    if (page == null) return false;
    await _openCollectionPage(page);
    return true;
  }

  // ---------------------------------------------------------------------------
  // HOME SCREEN ACTIONS
  // ---------------------------------------------------------------------------

  void _openTelegramLogin() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TelegramLoginScreen(
          language: widget.language,
          service: _telegramService,
        ),
      ),
    );
  }

  void _showConnectFirstMessage() {
    _setStatus(
      _am ? 'እባክዎ መጀመሪያ ቴሌግራምን ያገናኙ።' : 'Please connect Telegram first.',
    );
  }

  // ---------------------------------------------------------------------------
  // OPEN CHATS SCREEN
  // ---------------------------------------------------------------------------

  // ---------------------------------------------------------------------------
  // OPEN TELEGRAM CHAT
  // ---------------------------------------------------------------------------

  void _openChat(
    TelegramChat chat, {
    bool autoRead = false,
    bool readLatestOnly = false,
    bool startComposingMessage = false,
  }) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TelegramChatScreen(
          chat: chat,
          service: _telegramService,
          language: widget.language,
          autoReadOnOpen: autoRead,
          readLatestOnly: readLatestOnly,
          startComposingMessage: startComposingMessage,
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
                        onTap: () {
                          Navigator.pop(dialogContext, chat);
                        },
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

  // ---------------------------------------------------------------------------
  // CHAT COMMANDS
  // ---------------------------------------------------------------------------

  Future<void> _handleChatCommand({
    required bool autoRead,
    bool readLatestOnly = false,
  }) async {
    if (!_telegramConnected) {
      _setStatus(
        _am ? 'እባክዎ መጀመሪያ ቴሌግራምን ያገናኙ።' : 'Please connect Telegram first.',
      );
      return;
    }

    if (_telegramChats.isEmpty) {
      await _telegramService.refreshChats();

      if (!mounted) return;

      setState(() {
        _telegramChats = _telegramService.currentChats;
      });

      if (_telegramChats.isEmpty) {
        _setStatus(
          _am ? 'ውይይቶች አልተገኙም።' : 'No conversations were found.',
        );
        return;
      }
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
          : (_am ? '${chat.title} ውይይት እየተከፈተ ነው።' : 'Opening ${chat.title}.'),
    );
  }

  Future<void> _handleOpenNamedChat(
    String? contactName, {
    bool startComposingMessage = false,
  }) async {
    if (!_telegramConnected) {
      _setStatus(
        _am ? 'እባክዎ መጀመሪያ ቴሌግራምን ያገናኙ።' : 'Please connect Telegram first.',
      );
      return;
    }

    final query = (contactName ?? '').trim();

    if (query.isEmpty) {
      _setStatus(
        _am
            ? 'የእውቂያውን ስም አልሰማሁም። እንደገና ይሞክሩ።'
            : 'I could not identify the contact name. Please try again.',
      );
      return;
    }

    if (_telegramChats.isEmpty) {
      try {
        await _telegramService.refreshChats();
      } catch (error) {
        _setStatus(
          _am
              ? 'ውይይቶችን ማደስ አልተቻለም። $error'
              : 'Could not refresh Telegram chats. $error',
        );
        return;
      }

      if (!mounted) return;

      setState(() {
        _telegramChats = _telegramService.currentChats;
      });
    }

    if (_telegramChats.isEmpty) {
      _setStatus(
        _am
            ? 'በቴሌግራም ውስጥ ውይይቶች አልተገኙም።'
            : 'No Telegram conversations were found.',
      );
      return;
    }

    final normalizedQuery = query.toLowerCase().replaceAll(
          RegExp(r'\s+'),
          ' ',
        );

    final exactMatches = _telegramChats.where((chat) {
      final title = chat.title.trim().toLowerCase().replaceAll(
            RegExp(r'\s+'),
            ' ',
          );

      return title == normalizedQuery;
    }).toList();

    final matches = exactMatches.isNotEmpty
        ? exactMatches
        : _telegramChats.where((chat) {
            final title = chat.title.trim().toLowerCase();
            return title.contains(normalizedQuery);
          }).toList();

    if (matches.isEmpty) {
      _setStatus(
        _am
            ? '$query የሚባል ውይይት አልተገኘም። ስሙን ይፈትሹ ወይም “ውይይቶቼን አሳይ” ይበሉ።'
            : 'I could not find a chat named "$query". Check the name or say "Show my chats".',
      );
      return;
    }

    TelegramChat? selectedChat;

    if (matches.length == 1) {
      selectedChat = matches.first;
    } else {
      selectedChat = await _chooseChat(
        chats: matches,
        title: _am ? '$query ጋር የሚዛመዱ ውይይቶች' : 'Which "$query" conversation?',
      );
    }

    if (!mounted || selectedChat == null) return;

    _setStatus(
      startComposingMessage
          ? (_responseLanguage == 'am'
              ? '${selectedChat.title} ጋር ውይይት እየከፈትኩ ነው። መልዕክትዎን ለመናገር ይዘጋጁ።'
              : 'Opening your chat with ${selectedChat.title}. Get ready to dictate your message.')
          : (_responseLanguage == 'am'
              ? '${selectedChat.title} ውይይት ተከፍቷል። የመጨረሻው መልዕክት ይነበባል።'
              : 'Opened ${selectedChat.title}. Reading its latest message.'),
    );

    await _responseSpeechFuture;

    if (!mounted) return;

    _openChat(
      selectedChat,
      autoRead: !startComposingMessage,
      readLatestOnly: !startComposingMessage,
      startComposingMessage: startComposingMessage,
    );
  }

  // ---------------------------------------------------------------------------
  // STATUS AND RESPONSE SPEECH
  // ---------------------------------------------------------------------------

  void _setStatus(String value) {
    if (!mounted) return;

    setState(() {
      _statusMessage = value;
    });

    _responseSpeechFuture = _speakResponse(value);
  }

  // ---------------------------------------------------------------------------
  // SPEECH RECOGNITION
  // ---------------------------------------------------------------------------

  Future<void> _toggleListening() async {
    if (_isInitializing) return;

    if (_listeningForNavigation &&
        !_isListening &&
        _recognizedText.trim().isNotEmpty) {
      await _processRecognizedText(_recognizedText.trim());
      return;
    }

    if (_isListening) {
      if (_usingAmharicBackend) {
        await _stopAmharicRecording();
      } else {
        await _speech.stop();
        await Future<void>.delayed(const Duration(milliseconds: 150));
        final capturedText = _recognizedText.trim();

        if (mounted) {
          setState(() {
            _isListening = false;
            if (!_listeningForNavigation) {
              _statusMessage = _am ? 'ማዳመጥ ተቁሟል።' : 'Listening stopped.';
            }
          });
        }

        // Some speech services stop without delivering a finalResult callback.
        if (_listeningForNavigation && capturedText.isNotEmpty) {
          await _processRecognizedText(capturedText);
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
        _statusMessage = transcription.trim().isEmpty
            ? 'ድምፁ አልተለየም። እባክዎ እንደገና ይሞክሩ።'
            : 'ንግግሩ ታውቋል።';
      });

      if (transcription.trim().isEmpty) {
        _listeningForNavigation = false;
        return;
      }

      await _processRecognizedText(transcription);
    } catch (error) {
      if (!mounted) return;

      _listeningForNavigation = false;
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

              // Some Android recognition services report completion through
              // onStatus without a finalResult callback.
              final captured = _recognizedText.trim();
              if (_listeningForNavigation && captured.isNotEmpty) {
                setState(() {
                  _statusMessage = _am
                      ? 'ንግግርዎ ተይዟል። ለማጠናቀቅ የድምፅ ቁልፉን ይንኩ።'
                      : 'Speech captured. Tap Voice Navigation to finish and submit.';
                });
              } else if (captured.isNotEmpty && !_isProcessingResult) {
                unawaited(_processRecognizedText(captured));
              }
            }
          },
          onError: (error) {
            if (!mounted) return;

            _listeningForNavigation = false;
            setState(() {
              _isListening = false;
              _statusMessage = 'Speech error: ${error.errorMsg}';
            });
          },
        );

        if (_speechAvailable) {
          _availableLocales = await _speech.locales();
        }
      }

      if (!mounted) return;

      if (!_speechAvailable) {
        _listeningForNavigation = false;
        setState(() {
          _statusMessage = 'Speech recognition is unavailable.';
        });
        return;
      }

      final locale = _findEnglishLocale();

      if (locale == null) {
        _listeningForNavigation = false;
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

          if (result.finalResult && !_listeningForNavigation) {
            unawaited(_processRecognizedText(result.recognizedWords));
          }
        },
        listenFor: _listeningForNavigation
            ? const Duration(seconds: 60)
            : const Duration(seconds: 15),
        pauseFor: _listeningForNavigation
            ? const Duration(seconds: 20)
            : const Duration(seconds: 4),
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

  // ---------------------------------------------------------------------------
  // VOICE COMMAND PROCESSING
  // ---------------------------------------------------------------------------

  Future<void> _processRecognizedText(String text) async {
    if (text.trim().isEmpty || !mounted || _isProcessingResult) {
      return;
    }

    _isProcessingResult = true;

    try {
      final normalizedCommand = text
          .toLowerCase()
          .trim()
          .replaceAll(RegExp(r'[.!?,።፣፡፦]+$'), '')
          .replaceAll(RegExp(r'\s+'), ' ');
      final compactCommand =
          normalizedCommand.replaceAll(RegExp(r'[\s፣።፡፦,!.?;:]+'), '');

      // The first utterance starts the send workflow. The next utterance is
      // interpreted as the recipient's name, not as a general app command.
      if (_awaitingMessageRecipient) {
        _awaitingMessageRecipient = false;
        var recipient = text.trim();
        recipient = recipient.replaceFirst(
          RegExp(r'^(please\s+)?(send\s+(it\s+)?to|message|to)\s+',
              caseSensitive: false),
          '',
        );
        recipient = recipient.replaceFirst(RegExp(r'^ለ\s*'), '').trim();
        if (recipient.isEmpty) {
          _setStatus(_am
              ? 'የሰውየውን ስም እንደገና ይናገሩ።'
              : 'Please say the contact name again.');
          return;
        }
        await _handleOpenNamedChat(
          recipient,
          startComposingMessage: true,
        );
        return;
      }

      final startSendWorkflow = normalizedCommand == 'send message' ||
          normalizedCommand == 'send a message' ||
          normalizedCommand == 'compose message' ||
          normalizedCommand == 'write a message' ||
          compactCommand == 'መልዕክትላክ' ||
          compactCommand == 'መልእክትላክ' ||
          compactCommand == 'መልዕክትጻፍ' ||
          compactCommand == 'መልእክትፃፍ';
      if (startSendWorkflow) {
        if (!_telegramConnected) {
          _showConnectFirstMessage();
          return;
        }
        _awaitingMessageRecipient = true;
        _setStatus(_am
            ? 'ለማን መልዕክት መላክ ይፈልጋሉ? የእውቂያውን ስም ይናገሩ።'
            : 'Who would you like to message? Please say the contact name.');
        return;
      }

      // Handle language changes before page-navigation commands so this works
      // from Home, Settings, and other voice-navigation screens.
      final languageChanged = await _handleLanguageChangeCommand(text);
      if (languageChanged) return;

      if (_isReadUnreadCommand(text)) {
        _listeningForNavigation = false;
        _voicePageContext = null;
        _pendingNavigationPage = null;
        _responseLanguage = _am ? 'am' : 'en';
        await _readAllUnreadMessages();
        return;
      }

      // Handle explicit group-message requests before generic named-chat
      // parsing, so phrases such as "read group message" are never treated
      // as a contact literally named "group".
      if (await _handleGroupsPageCommand(
        text,
        allowSimpleName: _listeningForNavigation &&
            _voicePageContext == _VoiceMatePage.groups,
      )) {
        _listeningForNavigation = false;
        _voicePageContext = null;
        _pendingNavigationPage = null;
        return;
      }

      // Resolve a named person before checking for generic words such as
      // "chat" or "ቻት", otherwise a direct request opens the chat list.
      final namedChatQuery = _extractNamedChatQuery(text);
      final isUnreadPageNavigation =
          _listeningForNavigation && _voicePageContext == _VoiceMatePage.unread;
      if (namedChatQuery != null && !isUnreadPageNavigation) {
        _listeningForNavigation = false;
        _voicePageContext = null;
        _pendingNavigationPage = null;
        _responseLanguage = _am ? 'am' : 'en';
        await _handleOpenNamedChat(namedChatQuery);
        return;
      }

      if (_listeningForNavigation && _voicePageContext != null) {
        _listeningForNavigation = false;
        _responseLanguage = _am ? 'am' : 'en';
        final page = _voicePageContext!;
        _voicePageContext = null;
        await _handlePageVoiceCommand(page, text);
        return;
      }

      if (_listeningForNavigation) {
        _listeningForNavigation = false;
        _responseLanguage = _am ? 'am' : 'en';
        final handled = await _handleNaturalNavigation(text);
        if (!handled) {
          _setStatus(_am
              ? 'ገጹን አልተረዳሁም። ውይይቶች፣ ያልተነበቡ፣ ቡድኖች፣ እውቂያዎች ወይም ቅንብሮች ይበሉ።'
              : 'I did not recognize that page. Say chats, unread, groups, contacts, or settings.');
        }
        return;
      }

      if (_pendingNavigationPage != null) {
        _responseLanguage = _am ? 'am' : 'en';
        final handled = await _handleNaturalNavigation(text);
        if (handled) return;
      }

      // Understand page-navigation phrases from the main microphone too.
      _responseLanguage = _am ? 'am' : 'en';
      final navigationHandled = await _handleNaturalNavigation(text);
      if (navigationHandled) return;

      final result = _commandProcessor.process(text);

      if (result.command != null) {
        final language = result.command!.sourceLanguage;

        if (language == 'am' || language == 'en') {
          _responseLanguage = language;
        } else {
          _responseLanguage = _am ? 'am' : 'en';
        }
      } else {
        _responseLanguage = _am ? 'am' : 'en';
      }

      if (result.status == CommandStatus.confirmationRequired) {
        if (!mounted) return;
        final command = result.command!;
        final responseIsAmharic = _responseLanguage == 'am';

        final confirmed = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) => AlertDialog(
            title: Text(
              responseIsAmharic ? 'መልዕክት ማረጋገጫ' : 'Confirm message',
            ),
            content: Text(
              responseIsAmharic
                  ? 'ለ${command.recipientName} ይህን መልዕክት መላክ ይፈልጋሉ?\n\n'
                      '${command.messageText}'
                  : 'Send this message to ${command.recipientName}?\n\n'
                      '${command.messageText}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(
                  responseIsAmharic ? 'ይቅር' : 'Cancel',
                ),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(
                  responseIsAmharic ? 'አረጋግጥ' : 'Confirm',
                ),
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
              ? (responseIsAmharic
                  ? 'ተረጋግጧል። የመልዕክት መላክ ቀጣይ ደረጃ ነው።'
                  : 'Confirmed. Actual message sending is the next integration step.')
              : (responseIsAmharic ? 'መልዕክት መላኩ ተሰርዟል።' : 'Message cancelled.'),
        );
        return;
      }

      if (!mounted) return;

      switch (result.status) {
        case CommandStatus.unknown:
          _setStatus(
            _responseLanguage == 'am'
                ? 'ትእዛዙን አልተረዳሁም። እባክዎ እንደገና ይሞክሩ።'
                : 'I did not understand that command. Please try again.',
          );
          break;

        case CommandStatus.invalid:
          _setStatus(result.message);
          break;

        case CommandStatus.cancelled:
          _setStatus(
            _responseLanguage == 'am' ? 'ትእዛዙ ተሰርዟል።' : 'Command cancelled.',
          );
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

  // ---------------------------------------------------------------------------
  // EXECUTE VOICE COMMAND
  // ---------------------------------------------------------------------------

  Future<void> _executeVoiceCommand(VoiceCommand command) async {
    switch (command.intent) {
      case VoiceIntent.help:
        _setStatus(
          _responseLanguage == 'am'
              ? 'የሚገኙ ትእዛዞች፦\n'
                  '• ውይይቶቼን አሳይ\n'
                  '• መልዕክቶቼን አንብብ\n'
                  '• የመጨረሻውን መልዕክት\n'
                  '• አዲስ መልዕክቶችን አንብብ'
              : 'Available commands:\n'
                  '• Show my chats\n'
                  '• Read messages\n'
                  '• Read last message\n'
                  '• Read unread messages\n'
                  '• Help',
        );
        break;

      case VoiceIntent.listChats:
        if (!_telegramConnected) {
          _setStatus(
            _am ? 'እባክዎ መጀመሪያ ቴሌግራምን ያገናኙ።' : 'Please connect Telegram first.',
          );
        } else {
          if (_telegramChats.isEmpty) {
            await _telegramService.refreshChats();

            if (!mounted) return;

            setState(() {
              _telegramChats = _telegramService.currentChats;
            });
          }

          await _openCollectionPage(_VoiceMatePage.chats);
        }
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
        await _readAllUnreadMessages();
        break;

      case VoiceIntent.repeat:
        _setStatus(
          _responseLanguage == 'am'
              ? 'የመድገም ትእዛዝ ታውቋል።'
              : 'Repeat command recognized.',
        );
        break;

      case VoiceIntent.changeLanguage:
        _setStatus(
          _responseLanguage == 'am'
              ? 'ወደ አማርኛ ለመቀየር “አማርኛ”፣ ወደ እንግሊዝኛ ለመቀየር “እንግሊዝኛ” ይበሉ።'
              : 'Say “switch to Amharic” or “switch to English”.',
        );
        break;

      case VoiceIntent.cancel:
      case VoiceIntent.stop:
        _setStatus(
          _responseLanguage == 'am'
              ? 'ትእዛዙ ተሰርዟል።'
              : 'Command stopped or cancelled.',
        );
        break;

      case VoiceIntent.sendMessage:
        if (!_telegramConnected) {
          _showConnectFirstMessage();
          break;
        }
        _awaitingMessageRecipient = true;
        _setStatus(_responseLanguage == 'am'
            ? 'ለማን መልዕክት መላክ ይፈልጋሉ? የእውቂያውን ስም ይናገሩ።'
            : 'Who would you like to message? Please say the contact name.');
        break;

      case VoiceIntent.readChat:
        await _handleOpenNamedChat(command.recipientName);
        break;

      case VoiceIntent.searchContact:
      case VoiceIntent.searchMessage:
      case VoiceIntent.replyMessage:
      case VoiceIntent.unknown:
        _setStatus(
          _responseLanguage == 'am'
              ? 'ይህ ትእዛዝ ገና አልተገናኘም።'
              : 'This command has not been integrated yet.',
        );
        break;
    }
  }

  // ---------------------------------------------------------------------------
  // CLEANUP
  // ---------------------------------------------------------------------------

  @override
  void dispose() {
    unawaited(_speech.stop());
    unawaited(_amharicSpeechApi.dispose());

    unawaited(_telegramStatusSubscription?.cancel());
    unawaited(_telegramChatsSubscription?.cancel());

    unawaited(_responseTts.stop());
    unawaited(_responseAudioPlayer.dispose());
    _unreadAnnouncementTimer?.cancel();

    _telegramService.dispose();
    _languageNotifier.dispose();

    super.dispose();
  }
}

// -----------------------------------------------------------------------------
// REUSABLE CHAT COLLECTION PAGE (Chats, Unread Messages, Groups, Contacts)
// -----------------------------------------------------------------------------

class _VoiceMateChatListPage extends StatefulWidget {
  const _VoiceMateChatListPage({
    required this.title,
    required this.chats,
    required this.language,
    required this.emptyMessage,
    required this.onChatSelected,
    required this.onMicPressed,
    required this.onPageOpened,
    required this.onRefresh,
  });

  final String title;
  final List<TelegramChat> chats;
  final AppLanguage language;
  final String emptyMessage;
  final ValueChanged<TelegramChat> onChatSelected;
  final VoidCallback onMicPressed;
  final VoidCallback onPageOpened;
  final Future<void> Function() onRefresh;

  bool get _am => language == AppLanguage.amharic;

  @override
  State<_VoiceMateChatListPage> createState() => _VoiceMateChatListPageState();
}

class _VoiceMateChatListPageState extends State<_VoiceMateChatListPage> {
  bool _announced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_announced) return;
    _announced = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onPageOpened();
    });
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.title;
    final chats = widget.chats;
    final emptyMessage = widget.emptyMessage;
    final onChatSelected = widget.onChatSelected;
    final onMicPressed = widget.onMicPressed;
    final onRefresh = widget.onRefresh;
    final am = widget._am;
    const background = Color(0xFF080F20);
    const card = Color(0xFF17243D);
    return Scaffold(
      backgroundColor: background,
      appBar: AppBar(
        backgroundColor: background,
        foregroundColor: Colors.white,
        title: Text(title),
        actions: [
          IconButton(
            tooltip: am ? 'ወደ መነሻ ገጽ' : 'Home',
            icon: const Icon(Icons.home_rounded),
            onPressed: () {
              Navigator.of(context).popUntil((route) => route.isFirst);
            },
          ),
        ],
      ),
      floatingActionButton: Semantics(
        container: true,
        button: true,
        focusable: true,
        onTap: onMicPressed,
        excludeSemantics: true,
        label: am ? 'ትልቁ የድምፅ መቆጣጠሪያ ቁልፍ' : 'Large Voice Navigation button',
        hint: am
            ? 'አንድ ጊዜ ይንኩ፣ መመሪያውን ያዳምጡና ይናገሩ። ሲጨርሱ እንደገና ይንኩ።'
            : 'Tap once, wait for the spoken prompt, speak your command, then tap this same button again to finish and submit.',
        child: SizedBox(
          width: 244,
          height: 96,
          child: FloatingActionButton.extended(
            autofocus: true,
            tooltip: am
                ? 'የድምፅ መቆጣጠሪያ፤ ይንኩ፣ ይናገሩ፣ እንደገና ይንኩ'
                : 'Voice navigation: tap, speak, tap again to finish',
            heroTag: 'voicemate_page_voice_navigation',
            onPressed: onMicPressed,
            backgroundColor: const Color(0xFF586BFF),
            foregroundColor: Colors.white,
            icon: const Icon(Icons.mic_rounded, size: 44),
            label: Text(
              am ? 'በድምፅ ይቆጣጠሩ' : 'VOICE NAVIGATION',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
      ),
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onMicPressed,
        child: RefreshIndicator(
          onRefresh: onRefresh,
          child: chats.isEmpty
              ? ListView(
                  children: [
                    const SizedBox(height: 180),
                    Icon(Icons.inbox_rounded,
                        size: 58, color: Colors.white.withValues(alpha: 0.35)),
                    const SizedBox(height: 18),
                    Center(
                        child: Text(emptyMessage,
                            style: const TextStyle(color: Colors.white70))),
                  ],
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
                  itemCount: chats.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 9),
                  itemBuilder: (context, index) {
                    final chat = chats[index];
                    return Material(
                      color: card,
                      borderRadius: BorderRadius.circular(15),
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 15, vertical: 6),
                        leading: CircleAvatar(
                          backgroundColor:
                              const Color(0xFF5368FF).withValues(alpha: 0.18),
                          child: const Icon(Icons.chat_rounded,
                              color: Color(0xFF91A1FF)),
                        ),
                        title: Text(chat.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600)),
                        subtitle: chat.unreadCount > 0
                            ? Text(
                                am
                                    ? '${chat.unreadCount} ያልተነበቡ'
                                    : '${chat.unreadCount} unread',
                                style:
                                    const TextStyle(color: Color(0xFF9EACC5)))
                            : Text(am ? 'ውይይት' : 'Conversation',
                                style:
                                    const TextStyle(color: Color(0xFF9EACC5))),
                        trailing: const Icon(Icons.chevron_right_rounded,
                            color: Color(0xFF9EACC5)),
                        onTap: () => onChatSelected(chat),
                      ),
                    );
                  },
                ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// SETTINGS PAGE
// -----------------------------------------------------------------------------

class _VoiceMateSettingsPage extends StatelessWidget {
  const _VoiceMateSettingsPage({
    required this.languageNotifier,
    required this.onLanguageChanged,
    required this.onMicPressed,
  });

  final ValueListenable<AppLanguage> languageNotifier;
  final ValueChanged<AppLanguage> onLanguageChanged;
  final VoidCallback onMicPressed;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppLanguage>(
      valueListenable: languageNotifier,
      builder: (context, language, _) {
        final isAmharic = language == AppLanguage.amharic;

        return Scaffold(
          backgroundColor: const Color(0xFF080F20),
          appBar: AppBar(
            backgroundColor: const Color(0xFF080F20),
            foregroundColor: Colors.white,
            title: Text(isAmharic ? 'ቅንብሮች' : 'Settings'),
            actions: [
              IconButton(
                tooltip: isAmharic ? 'ወደ መነሻ ገጽ' : 'Home',
                icon: const Icon(Icons.home_rounded),
                onPressed: () {
                  Navigator.of(context).popUntil((route) => route.isFirst);
                },
              ),
            ],
          ),
          floatingActionButton: Semantics(
            container: true,
            button: true,
            focusable: true,
            onTap: onMicPressed,
            excludeSemantics: true,
            label: isAmharic
                ? 'ትልቁ የድምፅ መቆጣጠሪያ ቁልፍ'
                : 'Large Voice Navigation button',
            hint: isAmharic
                ? 'አንድ ጊዜ ይንኩ፣ ይናገሩ፣ ሲጨርሱ እንደገና ይንኩ።'
                : 'Tap once, wait for the prompt, speak, then tap again to finish.',
            child: SizedBox(
              width: 244,
              height: 96,
              child: FloatingActionButton.extended(
                autofocus: true,
                tooltip: isAmharic
                    ? 'የድምፅ መቆጣጠሪያ፤ ይንኩ፣ ይናገሩ፣ እንደገና ይንኩ'
                    : 'Voice navigation: tap, speak, tap again to finish',
                onPressed: onMicPressed,
                backgroundColor: const Color(0xFF586BFF),
                foregroundColor: Colors.white,
                icon: const Icon(Icons.mic_rounded, size: 44),
                label: Text(
                  isAmharic ? 'በድምፅ ይቆጣጠሩ' : 'VOICE NAVIGATION',
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
            ),
          ),
          body: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onMicPressed,
            child: ListView(
              padding: const EdgeInsets.all(18),
              children: [
                Card(
                  color: const Color(0xFF17243D),
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(
                          Icons.language_rounded,
                          color: Color(0xFF91A1FF),
                        ),
                        title: Text(
                          isAmharic ? 'የመተግበሪያ ቋንቋ' : 'App language',
                          style: const TextStyle(color: Colors.white),
                        ),
                        subtitle: Text(
                          isAmharic ? 'አሁን አማርኛ' : 'Currently English',
                          style: const TextStyle(color: Color(0xFF9EACC5)),
                        ),
                      ),
                      RadioGroup<AppLanguage>(
                        groupValue: language,
                        onChanged: (value) {
                          if (value != null) onLanguageChanged(value);
                        },
                        child: const Column(
                          children: [
                            RadioListTile<AppLanguage>(
                              value: AppLanguage.amharic,
                              activeColor: Color(0xFF91A1FF),
                              title: Text(
                                'አማርኛ',
                                style: TextStyle(color: Colors.white),
                              ),
                            ),
                            RadioListTile<AppLanguage>(
                              value: AppLanguage.english,
                              activeColor: Color(0xFF91A1FF),
                              title: Text(
                                'English',
                                style: TextStyle(color: Colors.white),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  color: const Color(0xFF17243D),
                  child: ListTile(
                    leading: const Icon(
                      Icons.record_voice_over_rounded,
                      color: Color(0xFF91A1FF),
                    ),
                    title: Text(
                      isAmharic ? 'የድምፅ መቆጣጠሪያ' : 'Voice controls',
                      style: const TextStyle(color: Colors.white),
                    ),
                    subtitle: Text(
                      isAmharic
                          ? 'በማይክሮፎኑ የገጽ ስሞችን ይናገሩ።'
                          : 'Use the microphone to say a page name, such as “open groups”.',
                      style: const TextStyle(color: Color(0xFF9EACC5)),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  color: const Color(0xFF17243D),
                  child: ListTile(
                    leading: const Icon(
                      Icons.info_outline_rounded,
                      color: Color(0xFF91A1FF),
                    ),
                    title: Text(
                      isAmharic ? 'ስለ VoiceMate' : 'About VoiceMate',
                      style: const TextStyle(color: Colors.white),
                    ),
                    subtitle: const Text(
                      'Bilingual Amharic-English voice-first Telegram assistant.',
                      style: TextStyle(color: Color(0xFF9EACC5)),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
