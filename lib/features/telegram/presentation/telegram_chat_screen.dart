import 'dart:async';
import 'dart:convert';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:speech_to_text/speech_to_text.dart';

import '../../../core/localization/app_language.dart';
import '../../speech/data/amharic_speech_api.dart';
import '../data/tdlib_service.dart';

class TelegramChatScreen extends StatefulWidget {
  const TelegramChatScreen({
    required this.chat,
    required this.service,
    required this.language,
    this.autoReadOnOpen = false,
    this.readLatestOnly = false,
    this.startComposingMessage = false,
    this.notificationMode = false,
    this.notificationMessages = const <TelegramMessage>[],
    super.key,
  });

  final TelegramChat chat;
  final TdlibService service;
  final AppLanguage language;

  // Automatically read messages after history has loaded.
  final bool autoReadOnOpen;

  // If true, read only the latest message.
  final bool readLatestOnly;
  final bool startComposingMessage;
  final bool notificationMode;
  final List<TelegramMessage> notificationMessages;

  @override
  State<TelegramChatScreen> createState() => _TelegramChatScreenState();
}

class _TelegramChatScreenState extends State<TelegramChatScreen> {
  static const String _amharicApiUrl =
      String.fromEnvironment('AMHARIC_API_URL');

  final FlutterTts _tts = FlutterTts();
  final AudioPlayer _audioPlayer = AudioPlayer();
  final SpeechToText _speech = SpeechToText();
  final AmharicSpeechApi _amharicSpeechApi = AmharicSpeechApi();
  final TextEditingController _messageController = TextEditingController();

  List<LocaleName> _availableLocales = [];
  bool _speechAvailable = false;
  bool _isListening = false;
  bool _isInitializingSpeech = false;
  bool _usingAmharicBackend = false;
  bool _isProcessingVoiceCommand = false;
  bool _voiceCommandHandled = false;
  String _recognizedText = '';
  String _voiceStatus = '';

  StreamSubscription<List<TelegramMessage>>? _messagesSubscription;
  Completer<void>? _audioCompletion;

  List<TelegramMessage> _messages = [];

  bool _isLoading = true;
  bool _isSpeaking = false;
  bool _stopRequested = false;
  bool _englishTtsConfigured = false;
  bool _autoReadStarted = false;
  bool _isComposingVoiceMessage = false;
  bool _awaitingSendConfirmation = false;
  bool _isSendingMessage = false;
  String _pendingDraft = '';
  TelegramMessage? _replyToMessage;
  int _notificationIndex = 0;
  bool _awaitingNotificationReplyChoice = false;

  String? _speechError;

  bool get _am => widget.language == AppLanguage.amharic;

  static final RegExp _amharicPattern = RegExp(
    r'[\u1200-\u137F\u1380-\u139F\u2D80-\u2DDF\uAB00-\uAB2F]+',
  );

  static final RegExp _languageSegmentPattern = RegExp(
    r'[\u1200-\u137F\u1380-\u139F\u2D80-\u2DDF\uAB00-\uAB2F]+|'
    r'[^\u1200-\u137F\u1380-\u139F\u2D80-\u2DDF\uAB00-\uAB2F]+',
  );

  @override
  void initState() {
    super.initState();

    _messages = widget.service.messagesForChat(widget.chat.id);
    if (widget.startComposingMessage) {
      _isComposingVoiceMessage = true;
      _voiceStatus = _am
          ? 'ማይክሮፎኑን ይጫኑና የሚልኩትን መልዕክት ይናገሩ።'
          : 'Tap the microphone and dictate the message you want to send.';
    }

    _messagesSubscription = widget.service.messagesStream.listen((messages) {
      if (!mounted) return;

      // The service broadcasts messages for different chats.
      // Only display the messages belonging to this screen.
      final chatMessages = messages
          .where((message) => message.chatId == widget.chat.id)
          .toList();

      setState(() {
        _messages = chatMessages;
        _isLoading = false;
      });

      if (widget.autoReadOnOpen &&
          !_autoReadStarted &&
          chatMessages.isNotEmpty) {
        _autoReadStarted = true;

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;

          if (widget.notificationMode &&
              widget.notificationMessages.isNotEmpty) {
            unawaited(_readNextNotificationMessage());
          } else {
            unawaited(
              _readMessagesAloud(
                latestOnly: widget.readLatestOnly,
              ),
            );
          }
        });
      }
    });

    widget.service.openChat(widget.chat.id);

    unawaited(_configureTts());
    if (widget.startComposingMessage) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_speakAutomatically(_voiceStatus));
      });
    }
  }

  Future<void> _configureTts() async {
    try {
      await _tts.awaitSpeakCompletion(true);
      await _tts.setSpeechRate(0.52);
      await _tts.setVolume(1.0);
      await _tts.setPitch(1.0);
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _speechError = 'Text-to-speech setup failed: $error';
      });
    }
  }

  Future<void> _selectEnglishTtsLanguage() async {
    if (_englishTtsConfigured) return;

    for (final locale in <String>['en-US', 'en-GB', 'en']) {
      try {
        final available = await _tts.isLanguageAvailable(locale);

        if (available == true || available == 1) {
          await _tts.setLanguage(locale);
          _englishTtsConfigured = true;
          return;
        }
      } catch (_) {
        // Try the next available English locale.
      }
    }

    throw StateError(
      'English text-to-speech is not available on this phone.',
    );
  }

  bool _containsAmharic(String text) {
    return _amharicPattern.hasMatch(text);
  }

  List<MapEntry<bool, String>> _splitMessageByLanguage(String text) {
    // The regex finds runs of Ethiopic text and runs of non-Ethiopic text.
    // Do NOT synthesize each Ethiopic word separately: that causes one HTTP
    // request and one audio playback for every word, creating long pauses.
    // Keep punctuation/spacing with the neighboring run and merge adjacent
    // runs that use the same voice. A normal Amharic sentence therefore
    // becomes one synthesis request.
    final segments = <MapEntry<bool, String>>[];
    var pendingNeutral = '';

    for (final match in _languageSegmentPattern.allMatches(text)) {
      final raw = match.group(0) ?? '';
      if (raw.isEmpty) continue;

      final hasAmharic = _containsAmharic(raw);
      final hasLatinOrDigit = RegExp(r'[A-Za-z0-9]').hasMatch(raw);

      // Whitespace and punctuation alone do not require a voice switch.
      if (!hasAmharic && !hasLatinOrDigit) {
        if (segments.isNotEmpty) {
          final previous = segments.removeLast();
          segments.add(MapEntry(previous.key, '${previous.value}$raw'));
        } else {
          pendingNeutral += raw;
        }
        continue;
      }

      final isAmharic = hasAmharic;
      final value = '$pendingNeutral$raw';
      pendingNeutral = '';

      if (segments.isNotEmpty && segments.last.key == isAmharic) {
        final previous = segments.removeLast();
        segments.add(MapEntry(isAmharic, '${previous.value}$value'));
      } else {
        segments.add(MapEntry(isAmharic, value));
      }
    }

    if (pendingNeutral.isNotEmpty && segments.isNotEmpty) {
      final previous = segments.removeLast();
      segments.add(MapEntry(previous.key, '${previous.value}$pendingNeutral'));
    }

    return segments
        .map((segment) => MapEntry(segment.key, segment.value.trim()))
        .where((segment) => segment.value.isNotEmpty)
        .toList();
  }

  Future<void> _speakAmharic(String text) async {
    if (_amharicApiUrl.trim().isEmpty) {
      throw StateError(
        'Amharic speech API URL is missing. '
        'Run the app with --dart-define=AMHARIC_API_URL=http://YOUR_PC_IP:8000',
      );
    }

    final baseUrl = _amharicApiUrl.replaceFirst(RegExp(r'/$'), '');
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
      String details;

      try {
        final decoded = jsonDecode(utf8.decode(response.bodyBytes));

        details = decoded is Map
            ? decoded['detail']?.toString() ?? 'Unknown speech API error'
            : decoded.toString();
      } catch (_) {
        details = 'HTTP ${response.statusCode}';
      }

      throw StateError('Amharic speech generation failed: $details');
    }

    if (response.bodyBytes.isEmpty) {
      throw StateError('The Amharic speech API returned empty audio.');
    }

    final completed = Completer<void>();
    _audioCompletion = completed;

    final subscription = _audioPlayer.onPlayerComplete.listen((_) {
      if (!completed.isCompleted) {
        completed.complete();
      }
    });

    try {
      await _audioPlayer.play(BytesSource(response.bodyBytes));
      await completed.future;
    } finally {
      await subscription.cancel();

      if (identical(_audioCompletion, completed)) {
        _audioCompletion = null;
      }
    }
  }

  Future<void> _speakAutomatically(String text) async {
    final segments = _splitMessageByLanguage(text);

    for (final segment in segments) {
      if (_stopRequested || !mounted) return;

      if (segment.key) {
        await _speakAmharic(segment.value);
      } else {
        await _selectEnglishTtsLanguage();
        await _tts.speak(segment.value);
      }
    }
  }

  Future<void> _readMessagesAloud({
    bool latestOnly = false,
  }) async {
    if (_isSpeaking) {
      await _stopReading();
      return;
    }

    var readableMessages =
        _messages.where((message) => message.text.trim().isNotEmpty).toList();

    if (latestOnly && readableMessages.isNotEmpty) {
      readableMessages = [readableMessages.last];
    }

    if (readableMessages.isEmpty) {
      _showMessage(
        _am ? 'ለማንበብ የሚችል ጽሑፍ የለም።' : 'There are no text messages to read.',
      );
      return;
    }

    setState(() {
      _isSpeaking = true;
      _stopRequested = false;
      _speechError = null;
    });

    try {
      for (final message in readableMessages) {
        if (_stopRequested || !mounted) break;

        await _speakAutomatically(message.text.trim());
      }
    } catch (error) {
      if (mounted && !_stopRequested) {
        final errorText = error.toString().replaceFirst('Bad state: ', '');

        setState(() {
          _speechError = errorText;
        });

        _showMessage(errorText);
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSpeaking = false;
          _stopRequested = false;
        });
      }
    }
  }

  Future<void> _readNextNotificationMessage() async {
    if (!mounted || !widget.notificationMode) return;

    if (_notificationIndex >= widget.notificationMessages.length) {
      Navigator.of(context).pop(true);
      return;
    }

    final message = widget.notificationMessages[_notificationIndex];
    final content = message.text.trim().isEmpty
        ? (_am ? 'የጽሑፍ ያልሆነ መልዕክት ደርሷል።' : 'You received a non-text message.')
        : message.text.trim();

    setState(() {
      _isSpeaking = true;
      _stopRequested = false;
      _replyToMessage = message;
      _awaitingNotificationReplyChoice = false;
      _voiceStatus = _am
          ? 'አዲስ መልዕክት ${_notificationIndex + 1} ከ ${widget.chat.title}።'
          : 'New message ${_notificationIndex + 1} from ${widget.chat.title}.';
    });

    try {
      await _speakAutomatically(content);
      if (!mounted || _stopRequested) return;

      // Mark this notification as read only after its audio has finished.
      widget.service.markMessagesAsRead(
        chatId: widget.chat.id,
        messageIds: [message.id],
      );

      final prompt = _am
          ? 'ለዚህ መልዕክት ምላሽ መስጠት ይፈልጋሉ? አዎ ወይም አይ ይበሉ።'
          : 'Would you like to reply to this message? Say yes or no.';
      setState(() {
        _isSpeaking = false;
        _awaitingNotificationReplyChoice = true;
        _voiceStatus = prompt;
      });
      await _speakAutomatically(prompt);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isSpeaking = false;
        _speechError = error.toString();
        _voiceStatus =
            _am ? 'መልዕክቱን ማንበብ አልተቻለም።' : 'I could not read this notification.';
      });
      _showMessage(_voiceStatus);
    }
  }

  Future<void> _continueNotificationQueue() async {
    if (!widget.notificationMode || !mounted) return;
    _notificationIndex++;
    _awaitingNotificationReplyChoice = false;
    _isComposingVoiceMessage = false;
    _awaitingSendConfirmation = false;
    _pendingDraft = '';
    _messageController.clear();
    await _readNextNotificationMessage();
  }

  Future<void> _stopReading() async {
    _stopRequested = true;

    final completion = _audioCompletion;

    if (completion != null && !completion.isCompleted) {
      completion.complete();
    }

    try {
      await _audioPlayer.stop();
      await _tts.stop();
    } catch (_) {
      // Keep the screen in its stopped state.
    }

    if (mounted) {
      setState(() {
        _isSpeaking = false;
      });
    }
  }

  Future<void> _toggleVoiceInput() async {
    if (_isInitializingSpeech || _isProcessingVoiceCommand) return;

    if (_isListening) {
      if (_usingAmharicBackend) {
        await _stopAmharicVoiceInput();
      } else {
        final captured = _recognizedText.trim();
        await _speech.stop();
        if (mounted) {
          setState(() => _isListening = false);
        }
        if (captured.isNotEmpty) {
          await _handleVoiceCommand(captured);
        }
      }
      return;
    }

    if (_isSpeaking) {
      await _stopReading();
    }

    _voiceCommandHandled = false;
    if (_am) {
      await _startAmharicVoiceInput();
    } else {
      await _startEnglishVoiceInput();
    }
  }

  Future<void> _startAmharicVoiceInput() async {
    setState(() {
      _isInitializingSpeech = true;
      _usingAmharicBackend = true;
      _recognizedText = '';
      _voiceStatus = 'የአማርኛ ድምፅ ስርዓትን በመክፈት ላይ...';
    });

    try {
      await _amharicSpeechApi.startRecording();
      if (!mounted) return;
      setState(() {
        _isListening = true;
        _voiceStatus = 'አሁን ይናገሩ። ለማቆም ማይክሮፎኑን ይጫኑ።';
      });
    } catch (error) {
      _usingAmharicBackend = false;
      if (mounted) {
        setState(() {
          _isListening = false;
          _voiceStatus = 'የድምፅ ስህተት: $error';
        });
      }
    } finally {
      if (mounted) setState(() => _isInitializingSpeech = false);
    }
  }

  Future<void> _stopAmharicVoiceInput() async {
    setState(() {
      _isInitializingSpeech = true;
      _isListening = false;
      _voiceStatus = 'ድምፁን በመተንተን ላይ...';
    });

    try {
      final transcription = await _amharicSpeechApi.stopAndTranscribe();
      if (!mounted) return;
      setState(() => _recognizedText = transcription);
      if (transcription.trim().isEmpty) {
        setState(() => _voiceStatus = 'ንግግሩ አልተለየም። እንደገና ይሞክሩ።');
      } else {
        await _handleVoiceCommand(transcription);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _voiceStatus = 'የአማርኛ ድምፅ ስህተት: $error');
      }
    } finally {
      _usingAmharicBackend = false;
      if (mounted) setState(() => _isInitializingSpeech = false);
    }
  }

  LocaleName? _findEnglishVoiceLocale() {
    for (final locale in _availableLocales) {
      final id = locale.localeId.toLowerCase().replaceAll('_', '-');
      if (id == 'en-us') return locale;
    }
    for (final locale in _availableLocales) {
      final id = locale.localeId.toLowerCase().replaceAll('_', '-');
      if (id == 'en' || id.startsWith('en-')) return locale;
    }
    return null;
  }

  Future<void> _startEnglishVoiceInput() async {
    setState(() {
      _isInitializingSpeech = true;
      _recognizedText = '';
      _voiceStatus = 'Initializing English speech recognition...';
    });

    try {
      if (!_speechAvailable) {
        _speechAvailable = await _speech.initialize(
          onStatus: (status) {
            if (!mounted) return;
            if (status == 'notListening' || status == 'done') {
              setState(() => _isListening = false);
              final captured = _recognizedText.trim();
              if (captured.isNotEmpty && !_isProcessingVoiceCommand) {
                unawaited(_handleVoiceCommand(captured));
              }
            }
          },
          onError: (error) {
            if (!mounted) return;
            setState(() {
              _isListening = false;
              _voiceStatus = 'Speech error: ${error.errorMsg}';
            });
          },
        );
        if (_speechAvailable) {
          _availableLocales = await _speech.locales();
        }
      }

      if (!_speechAvailable) {
        throw StateError('Speech recognition is unavailable.');
      }

      final locale = _findEnglishVoiceLocale();

      if (locale == null) {
        throw StateError('No English speech recognition language was found.');
      }

      setState(() => _voiceStatus = 'Listening... Speak now.');
      await _speech.listen(
        onResult: (result) {
          if (!mounted) return;
          setState(() => _recognizedText = result.recognizedWords);
          if (result.finalResult && result.recognizedWords.trim().isNotEmpty) {
            unawaited(_handleVoiceCommand(result.recognizedWords));
          }
        },
        listenFor: const Duration(seconds: 15),
        pauseFor: const Duration(seconds: 4),
        listenOptions: SpeechListenOptions(
          localeId: locale.localeId,
          partialResults: true,
          cancelOnError: true,
          listenMode: ListenMode.dictation,
        ),
      );
      if (mounted) setState(() => _isListening = _speech.isListening);
    } catch (error) {
      if (mounted) {
        setState(() {
          _isListening = false;
          _voiceStatus = 'Speech error: $error';
        });
      }
    } finally {
      if (mounted) setState(() => _isInitializingSpeech = false);
    }
  }

  String _compactVoiceText(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'[\s፣።!?.,:;]+'), '');

  Future<void> _handleVoiceCommand(String spokenText) async {
    final text = spokenText.trim();
    if (text.isEmpty ||
        !mounted ||
        _isProcessingVoiceCommand ||
        _voiceCommandHandled) {
      return;
    }

    _voiceCommandHandled = true;
    _isProcessingVoiceCommand = true;
    try {
      final value = text.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
      final compact = _compactVoiceText(text);

      if (_awaitingNotificationReplyChoice) {
        final yes = value == 'yes' ||
            value == 'yeah' ||
            value == 'yep' ||
            value == 'sure' ||
            value == 'okay' ||
            value == 'ok' ||
            compact == 'አዎ' ||
            compact == 'እሺ' ||
            compact == 'አዎን';
        final no = value == 'no' ||
            value == 'nope' ||
            value == 'not now' ||
            value == 'skip' ||
            compact == 'አይ' ||
            compact == 'አይደለም' ||
            compact == 'አይአመሰግናለሁ';

        if (yes) {
          _awaitingNotificationReplyChoice = false;
          _replyToMessage = widget.notificationMessages[_notificationIndex];
          _isComposingVoiceMessage = true;
          final prompt = _am
              ? 'ምላሽዎን ለመናገር ማይክሮፎኑን ይጫኑ። ሲጨርሱ እንደገና ይጫኑ።'
              : 'Tap the microphone and dictate your reply. Tap it again when you finish.';
          setState(() => _voiceStatus = prompt);
          await _speakAutomatically(prompt);
          return;
        }
        if (no) {
          await _continueNotificationQueue();
          return;
        }

        final prompt = _am ? 'አዎ ወይም አይ ይበሉ።' : 'Please say yes or no.';
        setState(() => _voiceStatus = prompt);
        await _speakAutomatically(prompt);
        return;
      }

      // While composing, the next recording is treated as message content,
      // not as a command. It is only staged for review; it is not sent.
      if (_isComposingVoiceMessage) {
        _isComposingVoiceMessage = false;
        await _prepareMessageDraft(text);
        return;
      }

      if (_awaitingSendConfirmation) {
        final confirm = value == 'confirm' ||
            value == 'yes' ||
            value == 'send it' ||
            value == 'send' ||
            compact == 'አረጋግጥ' ||
            compact == 'አዎ' ||
            compact == 'ላክ';
        final cancel = value == 'cancel' ||
            value == 'no' ||
            value == 'discard' ||
            compact == 'ሰርዝ' ||
            compact == 'ተወው' ||
            compact == 'አትላክ';

        if (confirm) {
          await _sendPendingMessage();
          return;
        }
        if (cancel) {
          _cancelPendingMessage();
          return;
        }

        final prompt = _am
            ? 'ለመላክ አረጋግጥ ይበሉ፣ ወይም ለመሰረዝ ሰርዝ ይበሉ።'
            : 'Say confirm to send, or cancel to discard the message.';
        setState(() => _voiceStatus = prompt);
        await _speakAutomatically(prompt);
        return;
      }

      final stopCommand = value == 'stop' ||
          value == 'stop reading' ||
          value == 'be quiet' ||
          compact.contains('አቁም') ||
          compact.contains('ዝምበል');
      if (stopCommand) {
        await _stopReading();
        if (mounted) {
          setState(() => _voiceStatus = _am ? 'ማንበብ ቆሟል።' : 'Reading stopped.');
        }
        return;
      }

      final latestCommand = value.contains('latest message') ||
          value.contains('last message') ||
          value == 'read latest' ||
          compact.contains('የመጨረሻውንመልዕክት') ||
          compact.contains('የመጨረሻመልዕክት') ||
          compact.contains('የመጨረሻውንአንብብ') ||
          compact.contains('የመጨረሻመልእክት') ||
          compact.contains('የመጨረሻውንመልእክት');
      if (latestCommand) {
        await _readMessagesAloud(latestOnly: true);
        return;
      }

      final readAllCommand = value == 'read' ||
          value.contains('read messages') ||
          value.contains('read all messages') ||
          value.contains('read conversation') ||
          value.contains('read chat') ||
          compact.contains('መልዕክቶችንአንብብ') ||
          compact.contains('መልእክቶችንአንብብ') ||
          compact.contains('መልዕክቶቼንአንብብ') ||
          compact.contains('መልእክቶቼንአንብብ') ||
          compact.contains('ውይይቱንአንብብ') ||
          compact.contains('ቻቱንአንብብ');
      if (readAllCommand) {
        await _readMessagesAloud();
        return;
      }

      final replyCommand = value == 'reply' ||
          value == 'reply to this' ||
          value == 'reply to this message' ||
          value == 'reply to the last message' ||
          compact.contains('መልስ') ||
          compact.contains('መልስስጥ');
      final composeCommand = value == 'send message' ||
          value == 'send a message' ||
          value == 'compose message' ||
          value == 'write message' ||
          value == 'new message' ||
          compact == 'መልዕክትላክ' ||
          compact == 'መልእክትላክ' ||
          compact == 'መልዕክትጻፍ' ||
          compact == 'መልእክትጻፍ';
      if (replyCommand || composeCommand) {
        if (replyCommand) {
          final target =
              _replyToMessage ?? (_messages.isNotEmpty ? _messages.last : null);
          if (target == null) {
            final none = _am
                ? 'ለመመለስ መልዕክት አልተገኘም።'
                : 'There is no message to reply to yet.';
            setState(() => _voiceStatus = none);
            await _speakAutomatically(none);
            return;
          }
          setState(() => _replyToMessage = target);
        }
        _isComposingVoiceMessage = true;
        final prompt = replyCommand
            ? (_am
                ? 'ማይክሮፎኑን ይጫኑና ምላሽዎን ይናገሩ። ሲጨርሱ እንደገና ይጫኑ።'
                : 'Tap the microphone to start recording your reply. Speak, then tap it again to finish.')
            : (_am
                ? 'ማይክሮፎኑን ይጫኑና የሚልኩትን መልዕክት ይናገሩ። ሲጨርሱ እንደገና ይጫኑ።'
                : 'Tap the microphone to start recording your message. Speak, then tap it again to finish.');
        setState(() => _voiceStatus = prompt);
        await _speakAutomatically(prompt);
        return;
      }

      final backCommand = value == 'back' ||
          value == 'go back' ||
          value == 'close chat' ||
          compact == 'ተመለስ' ||
          compact == 'ወደኋላ' ||
          compact.contains('ወደኋላተመለስ');
      if (backCommand) {
        await _stopReading();
        if (mounted) Navigator.of(context).pop();
        return;
      }

      final helpCommand = value == 'help' ||
          value == 'what can i say' ||
          compact.contains('እርዳታ');
      if (helpCommand) {
        final help = _am
            ? 'መልዕክቶችን አንብብ፣ የመጨረሻውን መልዕክት አንብብ፣ መልዕክት ላክ፣ መልስ ስጥ፣ አረጋግጥ፣ ሰርዝ፣ አቁም ወይም ተመለስ ይበሉ።'
            : 'Say read messages, read the latest message, send message, reply, confirm, cancel, stop reading, or go back.';
        setState(() => _voiceStatus = help);
        _showMessage(help);
        try {
          await _speakAutomatically(help);
        } catch (error) {
          _showMessage('Speech playback failed: $error');
        }
        return;
      }

      final notUnderstood = _am
          ? 'ትእዛዙን አልተረዳሁም። እርዳታ ይበሉ።'
          : 'I did not understand that command. Say help for examples.';
      setState(() {
        _recognizedText = text;
        _voiceStatus = notUnderstood;
      });
      _showMessage(notUnderstood);
      try {
        await _speakAutomatically(notUnderstood);
      } catch (error) {
        _showMessage('Speech playback failed: $error');
      }
    } finally {
      _isProcessingVoiceCommand = false;
    }
  }

  Future<void> _prepareMessageDraft(String text) async {
    final draft = text.trim();
    if (draft.isEmpty) return;
    setState(() {
      _pendingDraft = draft;
      _awaitingSendConfirmation = true;
      _recognizedText = draft;
      _voiceStatus =
          _am ? 'የመልዕክት ረቂቅ ተዘጋጅቷል።' : 'Message draft is ready for review.';
    });

    final prompt = _am
        ? 'የሚላከው መልዕክት፦ $draft። ለመላክ አረጋግጥ ይበሉ፣ ለመሰረዝ ሰርዝ ይበሉ።'
        : 'Your message is: $draft. Say confirm to send it, or cancel to discard it.';
    try {
      await _speakAutomatically(prompt);
    } catch (error) {
      _showMessage('Speech playback failed: $error');
    }
  }

  Future<void> _sendPendingMessage() async {
    if (_pendingDraft.trim().isEmpty || _isSendingMessage) return;
    setState(() {
      _isSendingMessage = true;
      _voiceStatus = _am ? 'መልዕክቱን በመላክ ላይ...' : 'Sending message...';
    });

    try {
      await widget.service.sendTextMessage(
        chatId: widget.chat.id,
        text: _pendingDraft,
        replyToMessageId: _replyToMessage?.id,
      );
      if (!mounted) return;
      final success = _am ? 'መልዕክቱ ተልኳል።' : 'Message sent successfully.';
      setState(() {
        _pendingDraft = '';
        _awaitingSendConfirmation = false;
        _replyToMessage = null;
        _messageController.clear();
        _voiceStatus = success;
      });
      try {
        await _speakAutomatically(success);
      } catch (speechError) {
        _showMessage('Message sent, but speech playback failed: $speechError');
      }
      if (widget.notificationMode && mounted) {
        await _continueNotificationQueue();
      }
    } catch (error) {
      if (!mounted) return;
      final failure = _am
          ? 'መልዕክቱን መላክ አልተቻለም። $error'
          : 'The message could not be sent. $error';
      setState(() => _voiceStatus = failure);
      _showMessage(failure);
      try {
        await _speakAutomatically(failure);
      } catch (_) {}
    } finally {
      if (mounted) setState(() => _isSendingMessage = false);
    }
  }

  void _cancelPendingMessage() {
    setState(() {
      _pendingDraft = '';
      _awaitingSendConfirmation = false;
      _isComposingVoiceMessage = false;
      _replyToMessage = null;
      _messageController.clear();
      _voiceStatus = _am ? 'መልዕክቱ ተሰርዟል።' : 'Message cancelled.';
    });
    unawaited(() async {
      await _speakAutomatically(_voiceStatus);
      if (widget.notificationMode && mounted) {
        await _continueNotificationQueue();
      }
    }());
  }

  void _selectReplyTarget(TelegramMessage message) {
    setState(() => _replyToMessage = message);
    final prompt = _am
        ? 'ለዚህ መልዕክት ምላሽ እየሰጡ ነው።'
        : 'You are replying to the selected message.';
    setState(() => _voiceStatus = prompt);
    unawaited(_speakAutomatically(prompt));
  }

  Future<void> _sendTypedMessage() async {
    final draft = _messageController.text.trim();
    if (draft.isEmpty || _isSendingMessage) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_am ? 'መልዕክት ይላክ?' : 'Send this message?'),
        content: Text(draft),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(_am ? 'ሰርዝ' : 'Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(_am ? 'አረጋግጥ እና ላክ' : 'Confirm and send'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      setState(() {
        _pendingDraft = draft;
        _awaitingSendConfirmation = true;
      });
      await _sendPendingMessage();
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message)),
      );
  }

  void _reload() {
    setState(() {
      _isLoading = true;
    });

    widget.service.openChat(widget.chat.id);
  }

  String _timeLabel(int seconds) {
    if (seconds <= 0) return '';

    final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);

    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');

    return '$hour:$minute';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.chat.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: _isListening
                ? (_am ? 'ማዳመጥ አቁም' : 'Stop listening')
                : (_am ? 'በድምፅ ትእዛዝ ይስጡ' : 'Use voice commands'),
            onPressed: _isInitializingSpeech ? null : _toggleVoiceInput,
            icon: Icon(
              _isInitializingSpeech
                  ? Icons.hourglass_top
                  : (_isListening ? Icons.mic : Icons.mic_none),
              color: _isListening ? Colors.red : null,
            ),
          ),
          IconButton(
            tooltip: _isSpeaking
                ? (_am ? 'ማንበብ አቁም' : 'Stop reading')
                : (_am ? 'መልዕክቶችን አንብብ' : 'Read messages aloud'),
            onPressed: _messages.isEmpty
                ? null
                : (_isSpeaking ? _stopReading : () => _readMessagesAloud()),
            icon: Icon(
              _isSpeaking ? Icons.stop : Icons.volume_up,
            ),
          ),
          IconButton(
            tooltip: _am ? 'መልዕክቶችን አድስ' : 'Refresh messages',
            onPressed: _isLoading ? null : _reload,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_replyToMessage != null)
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${_am ? 'ምላሽ ለ' : 'Replying to: '}${_replyToMessage!.senderName.isEmpty ? widget.chat.title : _replyToMessage!.senderName}: ${_replyToMessage!.text}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        tooltip: _am ? 'ምላሹን አጥፋ' : 'Clear reply',
                        onPressed: () => setState(() => _replyToMessage = null),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
              if (_awaitingSendConfirmation && _pendingDraft.isNotEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    border: Border.all(
                        color: Theme.of(context).colorScheme.outline),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_am ? 'የመልዕክት ረቂቅ' : 'Message preview',
                          style: Theme.of(context).textTheme.labelLarge),
                      const SizedBox(height: 6),
                      Text(_pendingDraft),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: _isSendingMessage
                                  ? null
                                  : _cancelPendingMessage,
                              child: Text(_am ? 'ሰርዝ' : 'Cancel'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: FilledButton(
                              onPressed: _isSendingMessage
                                  ? null
                                  : _sendPendingMessage,
                              child:
                                  Text(_am ? 'አረጋግጥ እና ላክ' : 'Confirm & send'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _messageController,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.newline,
                      decoration: InputDecoration(
                        hintText: _am ? 'መልዕክት ይጻፉ...' : 'Type a message...',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    tooltip: _am ? 'መልዕክት ላክ' : 'Send message',
                    onPressed: _isSendingMessage ? null : _sendTypedMessage,
                    icon: _isSendingMessage
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.send),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: _isInitializingSpeech || _isProcessingVoiceCommand
            ? null
            : _toggleVoiceInput,
        child: _isLoading && _messages.isEmpty
            ? const Center(
                child: CircularProgressIndicator(),
              )
            : _messages.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        _am
                            ? 'በዚህ ውይይት ውስጥ መልዕክት አልተገኘም።'
                            : 'No messages were found in this conversation.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : Column(
                    children: [
                      if (_isListening ||
                          _voiceStatus.isNotEmpty ||
                          _recognizedText.isNotEmpty)
                        Semantics(
                          liveRegion: true,
                          child: Container(
                            width: double.infinity,
                            margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Theme.of(context)
                                  .colorScheme
                                  .secondaryContainer,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _isListening
                                      ? (_am ? 'እያዳመጥኩ ነው...' : 'Listening...')
                                      : (_voiceStatus.isNotEmpty
                                          ? _voiceStatus
                                          : ''),
                                  style: Theme.of(context).textTheme.bodyMedium,
                                ),
                                if (_recognizedText.isNotEmpty) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    _recognizedText,
                                    style:
                                        Theme.of(context).textTheme.bodyLarge,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      if (_speechError != null)
                        MaterialBanner(
                          content: Text(_speechError!),
                          actions: [
                            TextButton(
                              onPressed: () {
                                setState(() {
                                  _speechError = null;
                                });
                              },
                              child: Text(_am ? 'ዝጋ' : 'Dismiss'),
                            ),
                          ],
                        ),
                      if (_isSpeaking)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                          child: Row(
                            children: [
                              const Icon(Icons.volume_up, size: 18),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _am
                                      ? 'መልዕክቶችን በማንበብ ላይ...'
                                      : 'Reading messages aloud...',
                                ),
                              ),
                              TextButton(
                                onPressed: _stopReading,
                                child: Text(_am ? 'አቁም' : 'Stop'),
                              ),
                            ],
                          ),
                        ),
                      Expanded(
                        child: ListView.builder(
                          reverse: true,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 16,
                          ),
                          itemCount: _messages.length,
                          itemBuilder: (context, index) {
                            final message =
                                _messages[_messages.length - 1 - index];

                            final outgoing = message.isOutgoing;
                            final colors = Theme.of(context).colorScheme;

                            final bubbleColor = outgoing
                                ? colors.primaryContainer
                                : colors.surfaceContainerHighest;

                            return GestureDetector(
                              onLongPress: () => _selectReplyTarget(message),
                              child: Align(
                                alignment: outgoing
                                    ? Alignment.centerRight
                                    : Alignment.centerLeft,
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth:
                                        MediaQuery.sizeOf(context).width * 0.82,
                                  ),
                                  child: Container(
                                    margin: const EdgeInsets.symmetric(
                                      vertical: 5,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 13,
                                      vertical: 9,
                                    ),
                                    decoration: BoxDecoration(
                                      color: bubbleColor,
                                      borderRadius: BorderRadius.circular(16),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.end,
                                      children: [
                                        if (!outgoing &&
                                            message.senderName.isNotEmpty)
                                          Align(
                                            alignment: Alignment.centerLeft,
                                            child: Text(
                                              message.senderName,
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .labelSmall
                                                  ?.copyWith(
                                                    color: colors.primary,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                            ),
                                          ),
                                        Align(
                                          alignment: Alignment.centerLeft,
                                          child: SelectableText(
                                            message.text.isEmpty
                                                ? '(${message.contentType})'
                                                : message.text,
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodyLarge,
                                          ),
                                        ),
                                        if (_timeLabel(message.date).isNotEmpty)
                                          Padding(
                                            padding:
                                                const EdgeInsets.only(top: 4),
                                            child: Text(
                                              _timeLabel(message.date),
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .labelSmall,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
      ),
    );
  }

  @override
  void dispose() {
    unawaited(_messagesSubscription?.cancel());
    unawaited(_speech.stop());
    unawaited(_tts.stop());
    unawaited(_audioPlayer.dispose());
    _messageController.dispose();

    super.dispose();
  }
}
