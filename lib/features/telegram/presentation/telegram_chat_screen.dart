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
    super.key,
  });

  final TelegramChat chat;
  final TdlibService service;
  final AppLanguage language;

  // Automatically read messages after history has loaded.
  final bool autoReadOnOpen;

  // If true, read only the latest message.
  final bool readLatestOnly;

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

          unawaited(
            _readMessagesAloud(
              latestOnly: widget.readLatestOnly,
            ),
          );
        });
      }
    });

    widget.service.openChat(widget.chat.id);

    unawaited(_configureTts());
  }

  Future<void> _configureTts() async {
    try {
      await _tts.awaitSpeakCompletion(true);
      await _tts.setSpeechRate(0.45);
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
    final segments = <MapEntry<bool, String>>[];

    for (final match in _languageSegmentPattern.allMatches(text)) {
      final segment = match.group(0)?.trim() ?? '';

      if (segment.isEmpty) continue;

      segments.add(
        MapEntry(_containsAmharic(segment), segment),
      );
    }

    return segments;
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
            ? 'መልዕክቶችን አንብብ፣ የመጨረሻውን መልዕክት አንብብ፣ አቁም ወይም ተመለስ ይበሉ።'
            : 'Say read messages, read the latest message, stop reading, or go back.';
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
      body: _isLoading && _messages.isEmpty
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
                                  style: Theme.of(context).textTheme.bodyLarge,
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

                          return Align(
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
                                  crossAxisAlignment: CrossAxisAlignment.end,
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
                                        padding: const EdgeInsets.only(top: 4),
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
                          );
                        },
                      ),
                    ),
                  ],
                ),
    );
  }

  @override
  void dispose() {
    unawaited(_messagesSubscription?.cancel());
    unawaited(_speech.stop());
    unawaited(_tts.stop());
    unawaited(_audioPlayer.dispose());

    super.dispose();
  }
}
