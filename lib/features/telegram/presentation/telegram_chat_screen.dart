import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:tesseract_ocr/tesseract_ocr.dart';
import 'package:tesseract_ocr/ocr_engine_config.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:video_player/video_player.dart';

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
  final AudioRecorder _voiceRecorder = AudioRecorder();
  final Stopwatch _voiceRecordingClock = Stopwatch();

  final TextRecognizer _textRecognizer =
      TextRecognizer(script: TextRecognitionScript.latin);

  final Map<int, Future<String?>> _mediaLoadFutures = <int, Future<String?>>{};

  final Map<int, String> _ocrTextByMessageId = <int, String>{};

  final Map<int, String> _mediaErrors = <int, String>{};

  final Set<int> _approvedVideoMessageIds = {};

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
  bool _hasAnnouncedVoiceCommands = false;
  bool _isAnnouncingVoiceCommands = false;
  bool _isPlayingVoiceMessage = false;
  bool _isVoicePaused = false;
  int? _downloadingVoiceMessageId;
  int? _playingVoiceMessageId;
  bool _stopRequested = false;
  bool _englishTtsConfigured = false;
  bool _autoReadStarted = false;
  bool _isComposingVoiceMessage = false;
  bool _awaitingSendConfirmation = false;
  bool _awaitingLeaveChatConfirmation = false;
  bool _isSendingMessage = false;
  String _pendingDraft = '';
  TelegramMessage? _replyToMessage;
  int _notificationIndex = 0;
  bool _awaitingNotificationReplyChoice = false;
  bool _awaitingNotificationVoicePlaybackChoice = false;
  TelegramMessage? _pendingIncomingVoiceMessage;
  bool _awaitingIncomingVoiceReply = false;
  Timer? _incomingVoiceReplyTimer;
  bool _isRecordingVoice = false;
  bool _voiceHoldStarted = false;
  bool _isSendingVoiceMessage = false;
  String? _pendingVoicePath;
  int _pendingVoiceDurationSeconds = 0;
  final Set<int> _knownMessageIds = <int>{};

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
    _knownMessageIds.addAll(_messages.map((message) => message.id));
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

      final newlyReceivedVoiceNotes = chatMessages.where((message) {
        final isNew = !_knownMessageIds.contains(message.id);
        _knownMessageIds.add(message.id);
        return isNew &&
            !message.isOutgoing &&
            message.contentType == 'messageVoiceNote';
      }).toList();

      setState(() {
        _messages = chatMessages;
        _isLoading = false;
      });

      // Never download or play a received voice note automatically. Only
      // announce its arrival and tell the user how to play it on request.
      if (newlyReceivedVoiceNotes.isNotEmpty && !widget.notificationMode) {
        final latestVoice = newlyReceivedVoiceNotes.last;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          unawaited(_announceReceivedVoiceMessage(latestVoice));
        });
      }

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

    debugPrint('VOICEMATE: Sending Amharic text to TTS: $text');

    final response = await http
        .post(
          uri,
          headers: {
            'Content-Type': 'application/json; charset=utf-8',
            'Accept': 'audio/mpeg',
            'ngrok-skip-browser-warning': 'true',
          },
          body: utf8.encode(jsonEncode({'text': text})),
        )
        .timeout(const Duration(seconds: 60));

    debugPrint(
      'VOICEMATE: TTS response: ${response.statusCode}, '
      'audio bytes: ${response.bodyBytes.length}',
    );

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

    debugPrint(
      'VOICEMATE: Speech segments: '
      '${segments.map((s) => '${s.key ? 'AMHARIC' : 'ENGLISH'}: ${s.value}').join(' | ')}',
    );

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

  Future<void> _playVoiceMessage(TelegramMessage message) async {
    if (message.contentType != 'messageVoiceNote') return;

    if (_playingVoiceMessageId == message.id && _isPlayingVoiceMessage) {
      await _audioPlayer.pause();
      if (mounted) {
        setState(() {
          _isPlayingVoiceMessage = false;
          _isVoicePaused = true;
        });
      }
      return;
    }

    if (_playingVoiceMessageId == message.id && _isVoicePaused) {
      await _audioPlayer.resume();
      if (mounted) {
        setState(() {
          _isPlayingVoiceMessage = true;
          _isVoicePaused = false;
        });
      }
      return;
    }

    if (mounted) {
      setState(() {
        _downloadingVoiceMessageId = message.id;
        _speechError = null;
      });
    }

    try {
      await _audioPlayer.stop();
      final path = await widget.service.downloadVoiceMessage(message);
      if (!mounted) return;

      setState(() {
        _downloadingVoiceMessageId = null;
        _playingVoiceMessageId = message.id;
        _isPlayingVoiceMessage = true;
        _isVoicePaused = false;
      });

      final playbackEnded = _audioPlayer.onPlayerStateChanged.firstWhere(
        (state) =>
            state == PlayerState.completed || state == PlayerState.stopped,
      );
      await _audioPlayer.play(DeviceFileSource(path));
      await playbackEnded;
    } catch (error) {
      if (mounted) {
        final messageText = error.toString().replaceFirst('Bad state: ', '');
        setState(() {
          _downloadingVoiceMessageId = null;
          _isPlayingVoiceMessage = false;
          _isVoicePaused = false;
          _playingVoiceMessageId = null;
          _speechError = messageText;
        });
        _showMessage(_am
            ? 'የድምፅ መልዕክቱን ማጫወት አልተቻለም።'
            : 'Could not play this voice message.');
      }
    } finally {
      if (mounted && _playingVoiceMessageId == message.id) {
        setState(() {
          _downloadingVoiceMessageId = null;
          _isPlayingVoiceMessage = false;
          _isVoicePaused = false;
          _playingVoiceMessageId = null;
        });
      }
    }
  }

  bool _isPhoto(TelegramMessage message) =>
      message.contentType == 'messagePhoto';

  bool _isAnimation(TelegramMessage message) =>
      message.contentType == 'messageAnimation';

  bool _isSticker(TelegramMessage message) =>
      message.contentType == 'messageSticker';

  bool _isVideo(TelegramMessage message) =>
      message.contentType == 'messageVideo';

  bool _isSupportedVisualMedia(TelegramMessage message) =>
      _isPhoto(message) ||
      _isAnimation(message) ||
      _isSticker(message) ||
      _isVideo(message);

  Future<String> _extractPhotoText(String path) async {
    // First try Amharic + English together.
    try {
      final config = OCRConfig(
        language: 'amh+eng',
        engine: OCREngine.tesseract,
      );

      final text = await TesseractOcr.extractText(
        path,
        config: config,
      );

      if (text.trim().isNotEmpty) {
        debugPrint('VOICEMATE: Tesseract OCR detected: $text');
        return text.trim();
      }
    } catch (error) {
      debugPrint('VOICEMATE: Tesseract OCR failed: $error');
    }

    // Fallback to the existing English/Latin OCR.
    try {
      final inputImage = InputImage.fromFilePath(path);
      final recognized = await _textRecognizer.processImage(inputImage);

      final text = recognized.text.trim();

      if (text.isNotEmpty) {
        debugPrint('VOICEMATE: ML Kit OCR detected: $text');
        return text;
      }
    } catch (error) {
      debugPrint('VOICEMATE: ML Kit OCR failed: $error');
    }

    return '';
  }

  Future<String?> _loadMessageMedia(TelegramMessage message) async {
    try {
      String path;

      if (_isPhoto(message)) {
        path = await widget.service.downloadPhoto(message);
      } else if (_isAnimation(message)) {
        path = await widget.service.downloadAnimation(message);
      } else if (_isSticker(message)) {
        path = await widget.service.downloadSticker(message);
      } else if (_isVideo(message)) {
        path = await widget.service.downloadVideo(message);
      } else {
        return null;
      }

      final file = File(path);
      if (!await file.exists()) {
        throw StateError('Downloaded media file does not exist.');
      }

      if (_isPhoto(message)) {
        final extractedText = await _extractPhotoText(path);

        if (extractedText.isNotEmpty) {
          _ocrTextByMessageId[message.id] = extractedText;
        } else {
          _ocrTextByMessageId.remove(message.id);
        }
      }

      if (mounted) {
        setState(() {
          _mediaErrors.remove(message.id);
        });
      }

      return path;
    } catch (error) {
      _mediaErrors[message.id] = error.toString();

      debugPrint(
        'VOICEMATE: Could not load media for message ${message.id}: $error',
      );

      if (mounted) setState(() {});

      return null;
    }
  }

  Future<String?> _getMessageMediaPath(TelegramMessage message) {
    return _mediaLoadFutures.putIfAbsent(
      message.id,
      () => _loadMessageMedia(message),
    );
  }

  Future<String> _getMessageTextForReading(
    TelegramMessage message,
  ) async {
    if (_isPhoto(message)) {
      // Wait for download and OCR to finish.
      await _getMessageMediaPath(message);

      final detectedText = _ocrTextByMessageId[message.id]?.trim() ?? '';

      debugPrint(
        'VOICEMATE: OCR text selected for reading: $detectedText',
      );

      if (detectedText.isNotEmpty) {
        return detectedText;
      }

      return _am
          ? 'ፎቶ ተቀብለዋል። ሊነበብ የሚችል ጽሑፍ አልተገኘም።'
          : 'A photo was received, but no readable text was detected.';
    }

    if (message.text.trim().isNotEmpty) {
      return message.text.trim();
    }

    return _am ? 'ይህ የጽሑፍ መልዕክት አይደለም።' : 'This is not a text message.';
  }

  Future<String> _getMessageContentForSpeech(
    TelegramMessage message,
  ) async {
    final text = message.text.trim();

    if (_isPhoto(message)) {
      // Always wait for the photo download and OCR, even when it has a caption.
      await _getMessageMediaPath(message);
      final extractedText = _ocrTextByMessageId[message.id]?.trim() ?? '';

      if (extractedText.isNotEmpty) {
        final ocrAnnouncement = _am
            ? 'በፎቶው ውስጥ የተገኘው ጽሑፍ፦ $extractedText'
            : 'Text found in the photo: $extractedText';
        return text.isEmpty ? ocrAnnouncement : '$text. $ocrAnnouncement';
      }

      if (text.isNotEmpty) return text;

      return _am
          ? 'ፎቶ ደርሷል። ሊነበብ የሚችል ጽሑፍ አልተገኘም።'
          : 'A photo was received, but no readable text was detected.';
    }

    if (_isVideo(message)) {
      return _am
          ? 'የቪዲዮ መልዕክት ደርሷል። ለማጫወት ፈቃድ ይጠየቃል።'
          : 'A video message was received. Permission is required before playing it.';
    }

    // Preserve ordinary text messages, including emojis.
    if (text.isNotEmpty) return text;

    if (_isAnimation(message)) {
      return _am ? 'አኒሜሽን GIF ደርሷል።' : 'An animated GIF was received.';
    }

    if (_isSticker(message)) {
      return _am ? 'ስቲከር ደርሷል።' : 'A sticker was received.';
    }

    return _am ? 'የሚዲያ መልዕክት ደርሷል።' : 'A media message was received.';
  }

  Widget _buildMessageMedia(TelegramMessage message) {
    final isSticker = _isSticker(message);

    return FutureBuilder<String?>(
      future: _getMessageMediaPath(message),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: SizedBox(
              width: isSticker ? 150 : double.infinity,
              height: isSticker ? 150 : 190,
              child: const Center(
                child: CircularProgressIndicator(),
              ),
            ),
          );
        }

        final path = snapshot.data;

        if (path == null || path.isEmpty) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              _am ? 'ሚዲያውን መጫን አልተቻለም።' : 'Could not load this media.',
            ),
          );
        }

        if (_isVideo(message)) {
          return _TelegramVideoPlayer(
            path: path,
            isAmharic: _am,
            playbackApproved:
                _approvedVideoMessageIds.contains(message.id),
          );
        }

        final image = Image.file(
          File(path),
          fit: BoxFit.contain,
          width: isSticker ? 190 : double.infinity,
          height: isSticker ? 190 : 280,
          errorBuilder: (context, error, stackTrace) {
            return Text(
              _am ? 'ምስሉን ማሳየት አልተቻለም።' : 'Could not display this image.',
            );
          },
        );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isSticker)
              Center(child: image)
            else
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: image,
              ),
            if (_isPhoto(message)) ...[
              const SizedBox(height: 8),
              if (_ocrTextByMessageId.containsKey(message.id))
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color:
                        Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _am ? 'በፎቶው ውስጥ የተገኘ ጽሑፍ' : 'Text detected in photo',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                      const SizedBox(height: 5),
                      SelectableText(
                        _ocrTextByMessageId[message.id]!,
                        style: Theme.of(context).textTheme.bodyLarge,
                      ),
                    ],
                  ),
                )
              else
                Text(
                  _am
                      ? 'በፎቶው ውስጥ ሊነበብ የሚችል የእንግሊዝኛ ጽሑፍ አልተገኘም።'
                      : 'No readable Latin-script text was detected in this photo.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
            ],
          ],
        );
      },
    );
  }

  bool _isVoiceNote(TelegramMessage message) {
    if (message.contentType == 'messageVoiceNote') return true;

    final content = message.rawData['content'];
    if (content is Map) {
      return content['@type'] == 'messageVoiceNote';
    }

    return false;
  }

  Future<void> _announceReceivedVoiceMessage(
    TelegramMessage message,
  ) async {
    if (!mounted || _awaitingNotificationReplyChoice) return;

    // Keep this exact message pending until the user taps and answers.
    _incomingVoiceReplyTimer?.cancel();
    _pendingIncomingVoiceMessage = message;
    _awaitingIncomingVoiceReply = true;

    final sender = message.senderName.trim().isNotEmpty
        ? message.senderName.trim()
        : widget.chat.title;

    final prompt = _am
        ? 'ከ $sender የድምፅ መልዕክት ደርሶዎታል። እንዳጫውትልዎት ይፈልጋሉ?'
        : '$sender sent you a voice message. Would you like me to play it?';

    setState(() {
      _voiceStatus = prompt;
    });

    try {
      await _speakAutomatically(prompt);
      if (!mounted || !_awaitingIncomingVoiceReply) return;

      final instruction = _am
          ? 'ለመመለስ በውይይቱ ውስጥ ባለ ማንኛውም ቦታ ይንኩና አዎ ወይም አይ ይበሉ።'
          : 'Tap anywhere in the conversation, then say yes or no.';
      setState(() => _voiceStatus = instruction);
      await _speakAutomatically(instruction);
    } catch (error) {
      debugPrint('VOICEMATE: Voice-note announcement failed: $error');
    }

    if (!mounted || !_awaitingIncomingVoiceReply) return;

    // Keep the pending question available until the user taps and answers.
  }

  Future<void> _startHoldVoiceRecording() async {
    if (_isRecordingVoice ||
        _isSendingVoiceMessage ||
        _isListening ||
        _isInitializingSpeech ||
        _pendingVoicePath != null) {
      return;
    }

    _voiceHoldStarted = true;
    try {
      final permitted = await _voiceRecorder.hasPermission();
      // The user may release while Android is displaying the permission dialog.
      if (!_voiceHoldStarted || !mounted) return;
      if (!permitted) {
        _voiceHoldStarted = false;
        _showMessage(_am
            ? 'የማይክሮፎን ፈቃድ ያስፈልጋል።'
            : 'Microphone permission is required to record a voice message.');
        return;
      }

      final directory = await getTemporaryDirectory();
      if (!_voiceHoldStarted || !mounted) return;
      final path =
          '${directory.path}${Platform.pathSeparator}voicemate_voice_${DateTime.now().microsecondsSinceEpoch}.ogg';

      await _audioPlayer.stop();
      if (!_voiceHoldStarted || !mounted) return;

      await _voiceRecorder.start(
        const RecordConfig(
          encoder: AudioEncoder.opus,
          sampleRate: 48000,
          numChannels: 1,
          bitRate: 64000,
        ),
        path: path,
      );

      // If the finger was released while recorder.start() was still pending,
      // stop immediately instead of leaving the microphone recording silently.
      if (!_voiceHoldStarted || !mounted) {
        final stoppedPath = await _voiceRecorder.stop();
        final cleanupPath = stoppedPath ?? path;
        final file = File(cleanupPath);
        if (await file.exists()) await file.delete();
        return;
      }
      _voiceRecordingClock
        ..reset()
        ..start();
      setState(() {
        _isRecordingVoice = true;
        _voiceStatus = _am
            ? 'ድምፅ እየቀረጽኩ ነው። ሲጨርሱ እጅዎን ያንሱ።'
            : 'Recording voice message. Release your finger when you finish.';
      });
      // Do not play TTS while recording: the phone speaker could be captured
      // in the outgoing voice note. The on-screen live status is accessible.
    } catch (error) {
      _voiceHoldStarted = false;
      if (mounted) {
        setState(() {
          _isRecordingVoice = false;
          _voiceStatus =
              _am ? 'ድምፅ መቅረጽ አልተቻለም።' : 'Could not start voice recording.';
        });
        _showMessage('$_voiceStatus $error');
      }
    }
  }

  Future<void> _finishHoldVoiceRecording() async {
    if (!_voiceHoldStarted) return;
    _voiceHoldStarted = false;
    if (!_isRecordingVoice) return;

    _voiceRecordingClock.stop();
    final duration = _voiceRecordingClock.elapsed.inSeconds;
    try {
      final path = await _voiceRecorder.stop();
      if (!mounted) return;
      if (path == null || path.isEmpty || duration < 1) {
        if (path != null && path.isNotEmpty) {
          final file = File(path);
          if (await file.exists()) await file.delete();
        }
        setState(() {
          _isRecordingVoice = false;
          _voiceStatus = _am
              ? 'ቀረጻው በጣም አጭር ነው። እንደገና ይሞክሩ።'
              : 'Recording was too short. Please try again.';
        });
        _showMessage(_voiceStatus);
        return;
      }

      setState(() {
        _isRecordingVoice = false;
        _pendingVoicePath = path;
        _pendingVoiceDurationSeconds = duration;
        _voiceStatus = _am
            ? 'የድምፅ መልዕክቱ ተቀርጿል። ከመላክዎ በፊት ያዳምጡት ወይም ይሰርዙት።'
            : 'Voice message recorded. Preview it or delete it before sending.';
      });
      unawaited(_speakAutomatically(_voiceStatus));
    } catch (error) {
      if (mounted) {
        setState(() {
          _isRecordingVoice = false;
          _voiceStatus =
              _am ? 'ቀረጻውን ማቆም አልተቻለም።' : 'Could not finish the recording.';
        });
        _showMessage('$_voiceStatus $error');
      }
    }
  }

  Future<void> _previewPendingVoiceMessage() async {
    final path = _pendingVoicePath;
    if (path == null) return;
    try {
      await _audioPlayer.stop();
      await _audioPlayer.play(DeviceFileSource(path));
    } catch (error) {
      _showMessage(_am
          ? 'ቀረጻውን ማጫወት አልተቻለም። $error'
          : 'Could not preview the recording. $error');
    }
  }

  Future<void> _discardPendingVoiceMessage() async {
    final path = _pendingVoicePath;
    setState(() {
      _pendingVoicePath = null;
      _pendingVoiceDurationSeconds = 0;
      _voiceStatus = _am ? 'ቀረጻው ተሰርዟል።' : 'Voice recording discarded.';
    });
    if (path != null) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
    if (mounted) unawaited(_speakAutomatically(_voiceStatus));
  }

  Future<void> _sendPendingVoiceMessage() async {
    final path = _pendingVoicePath;
    if (path == null || _isSendingVoiceMessage) return;
    setState(() {
      _isSendingVoiceMessage = true;
      _voiceStatus =
          _am ? 'የድምፅ መልዕክቱን በመላክ ላይ...' : 'Sending voice message...';
    });
    try {
      await widget.service.sendVoiceMessage(
        chatId: widget.chat.id,
        filePath: path,
        durationSeconds: _pendingVoiceDurationSeconds,
        replyToMessageId: _replyToMessage?.id,
      );
      if (!mounted) return;
      setState(() {
        _pendingVoicePath = null;
        _pendingVoiceDurationSeconds = 0;
        _replyToMessage = null;
        _voiceStatus =
            _am ? 'የድምፅ መልዕክቱ ተልኳል።' : 'Voice message sent successfully.';
      });
      try {
        final file = File(path);
        if (await file.exists()) {
          await file.delete();
        }
      } catch (error) {
        debugPrint('VOICEMATE: Could not delete sent voice recording: $error');
      }

      if (mounted) {
        unawaited(_speakAutomatically(_voiceStatus));
      }
    } catch (error) {
      if (mounted) {
        setState(() => _voiceStatus = _am
            ? 'የድምፅ መልዕክቱን መላክ አልተቻለም።'
            : 'Could not send the voice message.');
        _showMessage('$_voiceStatus $error');
      }
    } finally {
      if (mounted) setState(() => _isSendingVoiceMessage = false);
    }
  }

  Future<void> _playLatestVoiceMessage() async {
    final voiceMessages = _messages.where(_isVoiceNote).toList();
    if (voiceMessages.isEmpty) {
      final prompt = _am
          ? 'የድምፅ መልዕክት አልተገኘም።'
          : 'There are no voice messages in this chat.';
      setState(() => _voiceStatus = prompt);
      await _speakAutomatically(prompt);
      return;
    }
    await _playVoiceMessage(voiceMessages.last);
  }

  Future<void> _readMessagesAloud({
    bool latestOnly = false,
  }) async {
    if (_isSpeaking) {
      await _stopReading();
      return;
    }

    if (_messages.isEmpty) {
      final message = _am
          ? 'በዚህ ውይይት ውስጥ መልዕክት አልተገኘም።'
          : 'There are no messages in this conversation.';

      setState(() => _voiceStatus = message);
      await _speakAutomatically(message);
      return;
    }

    // The service stores messages oldest-first.
    final orderedMessages = List<TelegramMessage>.from(_messages)
      ..sort((a, b) => a.date.compareTo(b.date));

    if (latestOnly) {
      // Select the actual newest message BEFORE filtering its content.
      final latest = orderedMessages.last;

      if (_isVoiceNote(latest)) {
        await _askToPlayLatestVoiceMessage(latest);
        return;
      }

      final outgoing = latest.isOutgoing;
      final contact = widget.chat.title;

      final introduction = _am
          ? (outgoing
              ? 'ወደ $contact የላኩት የመጨረሻ መልዕክት፦'
              : 'ከ$contact የደረሰዎት የመጨረሻ መልዕክት፦')
          : (outgoing
              ? 'Your latest sent message to $contact is:'
              : 'Your latest received message from $contact is:');

      final content = await _getMessageTextForReading(latest);

      final dateTimeSpeech = _notificationDateTimeSpeech(latest.date);

      final announcement = '$introduction $dateTimeSpeech $content';

      setState(() {
        _isSpeaking = true;
        _stopRequested = false;
        _speechError = null;
        _voiceStatus = announcement;
      });

      try {
        debugPrint('VOICEMATE: Text selected for reading: $content');
        debugPrint('VOICEMATE: Full speech announcement: $announcement');

        await _speakAutomatically(announcement);
      } catch (error) {
        if (mounted) {
          _showMessage(
            'Speech playback failed: $error',
            announce: false,
          );
        }
      } finally {
        if (mounted) {
          setState(() => _isSpeaking = false);
        }
      }

      return;
    }

    final readableMessages = orderedMessages.where((message) {
      return _isVoiceNote(message) ||
          message.text.trim().isNotEmpty ||
          _isSupportedVisualMedia(message);
    }).toList();

    if (readableMessages.isEmpty) {
      final message =
          _am ? 'ለማንበብ የሚችል መልዕክት የለም።' : 'There are no readable messages.';

      _showMessage(message);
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

        if (_isVoiceNote(message)) {
          await _askToPlayLatestVoiceMessage(message);
        } else {
          final sender = message.isOutgoing
              ? (_am ? 'እርስዎ የላኩት።' : 'You sent:')
              : (_am ? 'የደረሰዎት መልዕክት።' : 'Received message:');

          final content = await _getMessageTextForReading(message);

          if (!mounted || _stopRequested) return;

          final senderName = message.senderName.trim();

          final announcement = senderName.isEmpty
              ? '$sender $content'
              : '$sender $senderName: $content';

          await _speakAutomatically(announcement);
        }
      }
    } catch (error) {
      if (mounted) {
        _showMessage(
          'Speech playback failed: $error',
          announce: false,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSpeaking = false);
      }
    }
  }

  Future<void> _askToPlayLatestVoiceMessage(
    TelegramMessage message,
  ) async {
    if (!mounted) return;

    _incomingVoiceReplyTimer?.cancel();

    final outgoing = message.isOutgoing;
    final contact = widget.chat.title;

    final prompt = _am
        ? (outgoing
            ? 'ወደ $contact የላኩት የመጨረሻ መልዕክት የድምፅ መልዕክት ነው። ማጫወት ይፈልጋሉ?'
            : 'ከ$contact የደረሰዎት የመጨረሻ መልዕክት የድምፅ መልዕክት ነው። ማጫወት ይፈልጋሉ?')
        : (outgoing
            ? 'Your latest sent message to $contact is a voice message. Would you like to play it?'
            : 'Your latest received message from $contact is a voice message. Would you like to play it?');

    setState(() {
      _pendingIncomingVoiceMessage = message;
      _awaitingIncomingVoiceReply = true;
      _isListening = false;
      _voiceStatus = prompt;
    });

    await _speakAutomatically(prompt);

    if (!mounted || !_awaitingIncomingVoiceReply) return;

    _voiceCommandHandled = false;

    final instruction = _am
        ? 'የድምፅ መልዕክቱን ለማጫወት ከፈለጉ በውይይቱ ላይ የትም ቦታ ይንኩና አዎ ይበሉ። ካልፈለጉ አይ ይበሉ።'
        : 'To replay the voice message, tap anywhere in the conversation and say yes. Say no if you do not want to replay it.';

    setState(() => _voiceStatus = instruction);
    await _speakAutomatically(instruction);
  }

  Future<void> _readNextNotificationMessage() async {
    if (!mounted || !widget.notificationMode) return;

    if (_notificationIndex >= widget.notificationMessages.length) {
      Navigator.of(context).pop(true);
      return;
    }

    final message = widget.notificationMessages[_notificationIndex];

    if (_isVoiceNote(message)) {
      setState(() {
        _replyToMessage = message;
        _isSpeaking = false;
      });

      await _announceReceivedVoiceMessage(message);
      return;
    }

    setState(() {
      _isSpeaking = true;
      _stopRequested = false;
      _replyToMessage = message;
      _awaitingNotificationReplyChoice = false;
      _awaitingNotificationVoicePlaybackChoice = false;
    });

    // Voice notes need a playback question, not a text announcement.
    if (!message.isOutgoing && message.contentType == 'messageVoiceNote') {
      final sender = message.senderName.trim().isNotEmpty
          ? message.senderName.trim()
          : widget.chat.title;

      final prompt = _am
          ? 'ከ $sender የድምፅ መልዕክት ደርሶዎታል። እንዳጫውትልዎት ይፈልጋሉ? አዎ ወይም አይ ይበሉ።'
          : '$sender sent you a voice message. Would you like me to play it? Say yes or no.';

      setState(() {
        _isSpeaking = false;
        _awaitingNotificationVoicePlaybackChoice = true;
        _pendingIncomingVoiceMessage = message;
        _awaitingIncomingVoiceReply = true;
        _voiceStatus = prompt;
      });

      await _speakAutomatically(prompt);

      if (!mounted || !_awaitingNotificationVoicePlaybackChoice) return;

      final instruction = _am
          ? 'ለመመለስ በውይይቱ ላይ የትም ቦታ ይንኩና አዎ ወይም አይ ይበሉ።'
          : 'Tap anywhere in the conversation, then say yes or no.';
      setState(() => _voiceStatus = instruction);
      await _speakAutomatically(instruction);
      return;
    }

    if (!message.isOutgoing && _isVideo(message)) {
      final sender = message.senderName.trim().isNotEmpty
          ? message.senderName.trim()
          : widget.chat.title;

      final prompt = _am
          ? 'ከ $sender የቪዲዮ መልዕክት ደርሶዎታል። '
              'ማጫወት ይፈልጋሉ? አዎ ወይም አይ ይበሉ።'
          : '$sender sent you a video. '
              'Would you like me to play it? Say yes or no.';

      setState(() {
        _isSpeaking = false;
        _awaitingNotificationVoicePlaybackChoice = true;
        _pendingIncomingVoiceMessage = message;
        _awaitingIncomingVoiceReply = true;
        _voiceStatus = prompt;
      });

      await _speakAutomatically(prompt);

      if (!mounted ||
          !_awaitingNotificationVoicePlaybackChoice) {
        return;
      }

      final instruction = _am
          ? 'በውይይቱ ላይ የትም ቦታ ይንኩና አዎ ወይም አይ ይበሉ።'
          : 'Tap anywhere in the conversation, then say yes or no.';

      setState(() => _voiceStatus = instruction);
      await _speakAutomatically(instruction);
      return;
    }

    // Normal text notification.
    final content = await _getMessageContentForSpeech(message);
    final dateTimeSpeech = _notificationDateTimeSpeech(message.date);

    final messageNumber = _am
        ? _amharicNumber(_notificationIndex + 1)
        : '${_notificationIndex + 1}';

    final announcement = _am
        ? 'አዲስ መልዕክት $messageNumber ከ ${widget.chat.title}። '
            '$dateTimeSpeech'
        : 'New message $messageNumber from ${widget.chat.title}. '
            '$dateTimeSpeech';

    setState(() {
      _voiceStatus = announcement;
    });

    try {
      await _speakAutomatically('$announcement $content');
      if (!mounted || _stopRequested) return;

      widget.service.markMessagesAsRead(
        chatId: widget.chat.id,
        messageIds: [message.id],
      );

      final prompt = _am
          ? 'ለዚህ መልዕክት ምላሽ መስጠት ይፈልጋሉ?'
          : 'Would you like to reply to this message?';

      setState(() {
        _isSpeaking = false;
        _awaitingNotificationReplyChoice = true;
        _voiceStatus = prompt;
      });

      await _speakAutomatically(prompt);

      if (!mounted || !_awaitingNotificationReplyChoice) return;

      final instruction = _am
          ? 'ለመመለስ በውይይቱ ላይ የትም ቦታ ይንኩና አዎ ወይም አይ ይበሉ።'
          : 'Tap anywhere in the conversation, then say yes or no.';
      setState(() => _voiceStatus = instruction);
      await _speakAutomatically(instruction);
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
        _isPlayingVoiceMessage = false;
        _isVoicePaused = false;
        _playingVoiceMessageId = null;
      });
    }
  }

  Future<void> _handleVoiceNavigationTap() async {
    if (_isInitializingSpeech ||
        _isProcessingVoiceCommand ||
        _isRecordingVoice ||
        _isAnnouncingVoiceCommands) {
      return;
    }

    // Preserve existing yes/no confirmation behavior.
    if (_awaitingIncomingVoiceReply ||
        _awaitingNotificationReplyChoice ||
        _awaitingNotificationVoicePlaybackChoice) {
      await _handleConversationTap();
      return;
    }

    // First tap: announce available commands.
    if (!_hasAnnouncedVoiceCommands) {
      _hasAnnouncedVoiceCommands = true;
      _isAnnouncingVoiceCommands = true;

      final help = _am
          ? 'መልዕክቶችን አንብብ፣ የመጨረሻውን መልዕክት አንብብ፣ መልዕክት ላክ፣ መልስ ስጥ፣ ድምፅ መልዕክት ለመቅረጽ በስክሪኑ ላይ ተጭነው ይያዙና ሲጨርሱ ይልቀቁ፣ አረጋግጥ፣ ሰርዝ፣ አቁም ወይም ተመለስ ይበሉ።'
          : 'Say read messages, read the latest message, send message, or reply. To record a voice message, press and hold anywhere in the conversation, then release when finished. Preview it and tap Send. Say confirm, cancel, stop reading, or go back.';

      if (mounted) {
        setState(() => _voiceStatus = help);
      }

      try {
        await _speakAutomatically(help);
      } finally {
        _isAnnouncingVoiceCommands = false;
      }

      return;
    }

    // Subsequent taps use the existing voice-navigation behavior.
    await _handleConversationTap();
  }

  Future<void> _handleConversationTap() async {
    if (_isInitializingSpeech ||
        _isProcessingVoiceCommand ||
        _isRecordingVoice) {
      return;
    }

    // A tap is the explicit confirmation that the user is ready to answer.
    if (_awaitingIncomingVoiceReply ||
        _awaitingNotificationReplyChoice ||
        _awaitingNotificationVoicePlaybackChoice) {
      _voiceCommandHandled = false;
    }

    await _toggleVoiceInput();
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

  bool _isPendingVoicePlayCommand(String value, String compact) {
    return <String>{
          'play',
          'listen',
          'replay',
          'play recording',
          'play the recording',
          'play recorded',
          'play recorded voice',
          'play recorded message',
          'listen to recording',
          'listen to the recording',
          'replay recording',
        }.contains(value) ||
        compact == 'አጫውት' ||
        compact == 'አዳምጥ' ||
        compact.contains('ቀረጻውንአጫውት') ||
        compact.contains('ድምፁንአጫውት') ||
        compact.contains('ድምጹንአጫውት') ||
        compact.contains('ቀረጻውንአዳምጥ');
  }

  bool _isPendingVoiceSendCommand(String value, String compact) {
    return <String>{
          'send',
          'send it',
          'send recording',
          'send the recording',
          'send voice',
          'send voice message',
          'send a voice message',
          'send the voice message',
        }.contains(value) ||
        compact == 'ላክ' ||
        compact.contains('ቀረጻውንላክ') ||
        compact.contains('ድምፁንላክ') ||
        compact.contains('ድምጹንላክ');
  }

  bool _isPendingVoiceDeleteCommand(String value, String compact) {
    return <String>{
          'delete',
          'discard',
          'cancel recording',
          'delete recording',
          'discard recording',
          'delete voice message',
        }.contains(value) ||
        compact == 'ሰርዝ' ||
        compact == 'ተወው' ||
        compact.contains('ቀረጻውንሰርዝ') ||
        compact.contains('ድምፁንሰርዝ') ||
        compact.contains('ድምጹንሰርዝ');
  }

  bool _isPlayVoiceCommand(String value, String compact) {
    final english = <String>{
      'play',
      'play it',
      'play voice',
      'play voice message',
      'play the voice message',
      'play recorded',
      'play recorded voice',
      'play recorded voice message',
      'play recording',
      'play the recording',
      'listen',
      'listen to it',
      'listen to voice',
      'listen to voice message',
      'replay',
      'replay voice',
      'replay voice message',
      'play latest voice',
      'play last voice',
    };

    final amharic = <String>{
      'አጫውት',
      'አዳምጥ',
      'ድምፁንአጫውት',
      'ድምጹንአጫውት',
      'የድምፅመልዕክትአጫውት',
      'የድምጽመልዕክትአጫውት',
      'የድምፅመልእክትአጫውት',
      'የድምጽመልእክትአጫውት',
      'የተቀዳውንድምፅአጫውት',
      'የተቀዳውንድምጽአጫውት',
      'እንደገናአጫውት',
    };

    return english.contains(value) ||
        amharic.contains(compact) ||
        value.contains('play voice message') ||
        value.contains('play the voice message') ||
        value.contains('play recorded') ||
        value.contains('play recording') ||
        value.contains('listen to voice') ||
        value.contains('replay voice') ||
        compact.contains('የድምፅመልዕክትአጫውት') ||
        compact.contains('የድምጽመልዕክትአጫውት') ||
        compact.contains('የድምፅመልእክትአጫውት') ||
        compact.contains('የድምጽመልእክትአጫውት');
  }

  bool _isRecordVoiceCommand(String value, String compact) {
    final english = <String>{
      'send voice',
      'send a voice',
      'send voice message',
      'send a voice message',
      'send voice note',
      'send a voice note',
      'record voice',
      'record a voice',
      'record voice message',
      'record a voice message',
      'record voice note',
      'record audio',
      'record audio message',
      'send audio',
      'send audio message',
      'make a voice message',
      'make voice message',
      'create a voice message',
      'voice message',
      'voice note',
    };

    final amharic = <String>{
      'የድምፅመልዕክትቅረጽ',
      'የድምጽመልዕክትቅረጽ',
      'የድምፅመልእክትቅረጽ',
      'የድምጽመልእክትቅረጽ',
      'የድምፅመልዕክትላክ',
      'የድምጽመልዕክትላክ',
      'የድምፅመልእክትላክ',
      'የድምጽመልእክትላክ',
      'ድምፅላክ',
      'ድምጽላክ',
      'ድምፅቅረጽ',
      'ድምጽቅረጽ',
    };

    final englishPattern = RegExp(
      r'\b(send|record|make|create)\b.*\b(voice|audio)\b.*\b(messages?|notes?|recording)\b',
    );

    return english.contains(value) ||
        amharic.contains(compact) ||
        englishPattern.hasMatch(value) ||
        RegExp(r'\b(voice|audio)\b.*\b(messages?|notes?)\b.*\b(send|record)\b')
            .hasMatch(value);
  }

  bool _isAffirmativeVoiceAnswer(String value, String compact) {
    const english = {
      'yes',
      'yeah',
      'yep',
      'yup',
      'sure',
      'okay',
      'ok',
      'alright',
      'of course',
      'go ahead',
      'do it',
      'confirm',
    };

    const amharic = {
      'አዎ',
      'አው',
      'አዎን',
      'እሺ',
      'እሺነው',
      'ትክክል',
    };

    return english.contains(value) || amharic.contains(compact);
  }

  bool _isNegativeVoiceAnswer(String value, String compact) {
    const english = {
      'no',
      'nope',
      'nah',
      'not now',
      'no thanks',
      'cancel',
      'skip',
      'do not',
    };

    const amharic = {
      'አይ',
      'አይደለም',
      'አይአመሰግናለሁ',
      'አይፈልግም',
    };

    return english.contains(value) || amharic.contains(compact);
  }

  bool _isCurrentChatGroupOrChannel() {
    final rawType = widget.chat.rawData['type'];

    if (rawType is! Map) return false;

    final type = Map<String, dynamic>.from(rawType);
    final typeName = type['@type'];

    return typeName == 'chatTypeBasicGroup' ||
        (typeName == 'chatTypeSupergroup' &&
            (type['is_channel'] == true || type['is_channel'] == false));
  }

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
      // Android speech recognition may append a full stop or comma to a
      // short command (for example, "send message."). Normalize punctuation
      // before matching so the compose command is not rejected as unknown.
      final value = text
          .toLowerCase()
          .replaceAll('’', "'")
          .replaceAll(RegExp(r'[\u200B\uFEFF]'), '')
          .replaceAll(RegExp(r'^[\s,.;:!?፣።፡፦]+|[\s,.;:!?፣።፡፦]+$'), '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      final compact = _compactVoiceText(value);

      // ------------------------------------------------------------------
      // RETURN TO HOME PAGE — ENGLISH AND AMHARIC
      // ------------------------------------------------------------------
      final goHomeCommand = value == 'go home' ||
          value == 'home' ||
          value == 'home page' ||
          value == 'open home' ||
          value == 'open home page' ||
          value == 'return home' ||
          value == 'return to home' ||
          value == 'return to the home page' ||
          value == 'return to home page' ||
          value == 'go to home' ||
          value == 'go to the home page' ||
          value == 'back to home' ||
          value == 'back to the home page' ||
          value == 'go back home' ||
          value == 'take me home' ||
          compact.contains('ወደቤትተመለስ') ||
          compact.contains('ወደመነሻገጽተመለስ') ||
          compact.contains('ወደመነሻገጽ') ||
          compact.contains('መነሻገጽክፈት') ||
          compact.contains('ወደቤትሂድ') ||
          compact == 'መነሻ' ||
          compact == 'መነሻገጽ';

      if (goHomeCommand) {
        await _stopReading();

        if (!mounted) return;

        final response =
            _am ? 'ወደ መነሻ ገጽ እመለሳለሁ።' : 'I am returning to the Home page.';

        try {
          await _speakAutomatically(response);
        } catch (_) {
          // Continue navigation even if speech fails.
        }

        if (!mounted) return;

        Navigator.of(context).pop('goHome');
        return;
      }

      // ------------------------------------------------------------
      // PENDING VOICE RECORDING COMMANDS
      // These commands must be checked BEFORE message composition,
      // text confirmation, and normal chat commands.
      // ------------------------------------------------------------

      if (_pendingVoicePath != null) {
        if (_isPendingVoicePlayCommand(value, compact)) {
          await _previewPendingVoiceMessage();
          return;
        }

        if (_isPendingVoiceSendCommand(value, compact)) {
          await _sendPendingVoiceMessage();
          return;
        }

        if (_isPendingVoiceDeleteCommand(value, compact)) {
          await _discardPendingVoiceMessage();
          return;
        }
      }

      if (_awaitingNotificationVoicePlaybackChoice &&
          _pendingIncomingVoiceMessage != null) {
        final yes = _isAffirmativeVoiceAnswer(value, compact) ||
            _isPlayVoiceCommand(value, compact);

        final no = _isNegativeVoiceAnswer(value, compact);

        if (yes || no) {
          _incomingVoiceReplyTimer?.cancel();

          final selectedMessage = _pendingIncomingVoiceMessage!;

          setState(() {
            _awaitingNotificationVoicePlaybackChoice = false;
            _awaitingIncomingVoiceReply = false;
            _pendingIncomingVoiceMessage = null;
            _isListening = false;
          });

          if (yes) {
            if (_isVideo(selectedMessage)) {
              final response = _am
                  ? 'ቪዲዮውን እያጫወትኩ ነው።'
                  : 'Playing the video.';

              setState(() {
                _approvedVideoMessageIds.add(selectedMessage.id);
                _voiceStatus = response;
              });

              await _speakAutomatically(response);
            } else {
              final response = _am
                  ? 'የድምፅ መልዕክቱን እያጫወትኩ ነው።'
                  : 'Playing the voice message.';

              setState(() => _voiceStatus = response);
              await _speakAutomatically(response);

              if (!mounted) return;
              await _playVoiceMessage(selectedMessage);
            }
          } else {
            final response = _am
                ? 'እሺ። አላጫውተውም።'
                : 'Okay. I will not play it.';

            setState(() => _voiceStatus = response);
            await _speakAutomatically(response);
          }

          if (!mounted) return;

          // Ask about replying after the playback decision.
          final replyPrompt = _am
              ? 'ለዚህ መልዕክት ምላሽ መስጠት ይፈልጋሉ? አዎ ወይም አይ ይበሉ።'
              : 'Would you like to reply to this message? Say yes or no.';

          setState(() {
            _awaitingNotificationReplyChoice = true;
            _voiceStatus = replyPrompt;
          });

          await _speakAutomatically(replyPrompt);

          if (!mounted || !_awaitingNotificationReplyChoice) return;

          final instruction = _am
              ? 'ለመመለስ በውይይቱ ላይ የትም ቦታ ይንኩና አዎ ወይም አይ ይበሉ።'
              : 'Tap anywhere in the conversation, then say yes or no.';
          setState(() => _voiceStatus = instruction);
          await _speakAutomatically(instruction);
          return;
        }

        final prompt = _am
            ? 'አዎ ወይም አይ ለማለት በውይይቱ ላይ የትም ቦታ ይንኩ።'
            : 'Tap anywhere in the conversation, then say yes or no.';
        setState(() => _voiceStatus = prompt);
        await _speakAutomatically(prompt);
        return;
      }

      if (_awaitingNotificationReplyChoice) {
        final yes = _isAffirmativeVoiceAnswer(value, compact);

        final no = _isNegativeVoiceAnswer(value, compact);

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

      // Answering whether to play an incoming voice message.
      if (_awaitingIncomingVoiceReply && _pendingIncomingVoiceMessage != null) {
        final yes = _isAffirmativeVoiceAnswer(value, compact) ||
            _isPlayVoiceCommand(value, compact);

        final no = _isNegativeVoiceAnswer(value, compact);

        if (yes || no) {
          _incomingVoiceReplyTimer?.cancel();

          final selectedMessage = _pendingIncomingVoiceMessage!;

          setState(() {
            _awaitingIncomingVoiceReply = false;
            _pendingIncomingVoiceMessage = null;
            _isListening = false;
          });

          if (yes) {
            await _speech.stop();

            if (_isVideo(selectedMessage)) {
              setState(() {
                _approvedVideoMessageIds.add(selectedMessage.id);
                _voiceStatus = _am
                    ? 'ቪዲዮውን እያጫወትኩ ነው።'
                    : 'Playing the video.';
              });

              await _speakAutomatically(_voiceStatus);
            } else {
              final response = _am
                  ? 'የድምፅ መልዕክቱን እያጫወትኩ ነው።'
                  : 'Playing the voice message.';

              setState(() => _voiceStatus = response);
              await _speakAutomatically(response);

              if (!mounted) return;
              await _playVoiceMessage(selectedMessage);
            }
          } else {
            final response = _am
                ? 'እሺ። የድምፅ መልዕክቱን አላጫወትኩም።'
                : 'Okay. I will not play the voice message.';

            setState(() => _voiceStatus = response);
            await _speakAutomatically(response);
          }

          if (!mounted) return;

          if (widget.notificationMode) {
            final replyPrompt = _am
                ? 'ለዚህ መልዕክት መልስ መስጠት ይፈልጋሉ? አዎ ወይም አይ ይበሉ።'
                : 'Would you like to reply to this message? Say yes or no.';

            setState(() {
              _awaitingNotificationReplyChoice = true;
              _voiceStatus = replyPrompt;
            });

            await _speakAutomatically(replyPrompt);

            if (!mounted || !_awaitingNotificationReplyChoice) return;

            final instruction = _am
                ? 'ለመመለስ በውይይቱ ላይ የትም ቦታ ይንኩና አዎ ወይም አይ ይበሉ።'
                : 'Tap anywhere in the conversation, then say yes or no.';
            setState(() => _voiceStatus = instruction);
            await _speakAutomatically(instruction);
          }

          return;
        }

        // Do not interpret an unclear answer as permission to play.
        final retryPrompt =
            _am ? 'ይቅርታ። አዎ ወይም አይ ይበሉ።' : 'Sorry, please say yes or no.';

        setState(() => _voiceStatus = retryPrompt);
        await _speakAutomatically(retryPrompt);

        if (mounted && _awaitingIncomingVoiceReply) {
          final instruction = _am
              ? 'በውይይቱ ላይ የትም ቦታ ይንኩና አዎ ወይም አይ ይበሉ።'
              : 'Tap anywhere in the conversation, then say yes or no.';
          setState(() => _voiceStatus = instruction);
          await _speakAutomatically(instruction);
        }

        return;
      }

      // ------------------------------------------------------------
      // LEAVE GROUP OR CHANNEL — ALWAYS REQUIRE CONFIRMATION
      // ------------------------------------------------------------
      if (_awaitingLeaveChatConfirmation) {
        final yes = _isAffirmativeVoiceAnswer(value, compact);
        final no = _isNegativeVoiceAnswer(value, compact);

        if (no) {
          setState(() {
            _awaitingLeaveChatConfirmation = false;
            _voiceStatus = _am
                ? 'ከቡድኑ ወይም ከቻናሉ የመውጣት ጥያቄ ተሰርዟል።'
                : 'Leaving the group or channel was cancelled.';
          });
          await _speakAutomatically(_voiceStatus);
          return;
        }

        if (!yes) {
          final prompt = _am
              ? 'እባክዎ አዎ ወይም አይ ይበሉ።'
              : 'Please say yes to leave, or no to cancel.';
          setState(() => _voiceStatus = prompt);
          await _speakAutomatically(prompt);
          return;
        }

        setState(() {
          _awaitingLeaveChatConfirmation = false;
          _voiceStatus =
              _am ? 'ከውይይቱ በመውጣት ላይ...' : 'Leaving the group or channel...';
        });

        await _stopReading();

        try {
          await widget.service.leaveGroupOrChannel(widget.chat);

          if (!mounted) return;

          final success = _am
              ? 'ከ${widget.chat.title} ቡድን ወይም ቻናል ወጥተዋል።'
              : 'You have left ${widget.chat.title}.';
          await _speakAutomatically(success);

          if (!mounted) return;
          Navigator.of(context).pop('leftChat');
        } catch (error) {
          if (!mounted) return;

          final failure = _am
              ? 'ከቡድኑ ወይም ከቻናሉ መውጣት አልተቻለም።'
              : 'I could not leave this group or channel. Please try again.';
          setState(() => _voiceStatus = failure);
          await _speakAutomatically(failure);
          debugPrint('VOICEMATE: Leave chat failed: $error');
        }
        return;
      }

      final leaveCommand = value == 'leave' ||
          value == 'leave group' ||
          value == 'leave this group' ||
          value == 'leave channel' ||
          value == 'leave this channel' ||
          value == 'leave group chat' ||
          value == 'leave this chat' ||
          compact.contains('ቡድኑንልቀቅ') ||
          compact.contains('ቻናሉንልቀቅ') ||
          compact.contains('ከቡድኑውጣ') ||
          compact.contains('ከቻናሉውጣ');

      if (leaveCommand) {
        if (!_isCurrentChatGroupOrChannel()) {
          final message = _am
              ? 'ይህ የግል ውይይት ነው። ከቡድን ወይም ከቻናል ብቻ መውጣት ይቻላል።'
              : 'This is a private conversation. You can only leave a group or channel.';
          setState(() => _voiceStatus = message);
          await _speakAutomatically(message);
          return;
        }

        final prompt = _am
            ? 'ከ${widget.chat.title} መውጣት ይፈልጋሉ? እርግጠኛ ከሆኑ አዎ፣ ለመሰረዝ አይ ይበሉ።'
            : 'Are you sure you want to leave ${widget.chat.title}? Say yes to confirm or no to cancel.';
        setState(() {
          _awaitingLeaveChatConfirmation = true;
          _voiceStatus = prompt;
        });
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

      // Without a pending recording, play the latest received voice message.
      final playVoiceCommand = value == 'play' ||
          value == 'listen' ||
          value == 'replay' ||
          value == 'play voice' ||
          value == 'play voice message' ||
          value == 'play the voice message' ||
          value == 'play latest voice' ||
          value == 'play last voice' ||
          compact == 'አጫውት' ||
          compact == 'አዳምጥ' ||
          compact.contains('የድምፅመልዕክትአጫውት') ||
          compact.contains('የድምጽመልዕክትአጫውት') ||
          compact.contains('የድምፅመልእክትአጫውት') ||
          compact.contains('የድምጽመልእክትአጫውት');

      if (playVoiceCommand) {
        await _playLatestVoiceMessage();
        return;
      }

      if (_isRecordVoiceCommand(value, compact)) {
        _isComposingVoiceMessage = false;
        final prompt = _am
            ? 'የድምፅ መልዕክት ለመቅረጽ በውይይቱ ላይ ባለ ቦታ ጣትዎን ተጭነው ይያዙ። ሲጨርሱ ይልቀቁ። ከዚያ ቀረጻውን ያዳምጡና ላክ ይጫኑ።'
            : 'To record a voice message, press and hold anywhere in the conversation area. Recording starts only while you hold. Release when you finish, preview the recording, then tap Send.';
        setState(() => _voiceStatus = prompt);
        await _speakAutomatically(prompt);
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

      // This mode is for dictating a text message, not recording a voice note.
      if (_isComposingVoiceMessage) {
        _isComposingVoiceMessage = false;
        await _prepareMessageDraft(text);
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
      final composeCommand = <String>{
            'send message',
            'send a message',
            'send me a message',
            'compose message',
            'compose a message',
            'write message',
            'write a message',
            'new message',
            'start a message',
            'start composing',
          }.contains(value) ||
          compact == 'መልዕክትላክ' ||
          compact == 'መልእክትላክ' ||
          compact == 'መልዕክትጻፍ' ||
          compact == 'መልእክትጻፍ' ||
          compact == 'መልዕክትመላክ' ||
          compact == 'መልእክትመላክ';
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
        debugPrint('VOICEMATE: In-chat compose command recognized.');
        await _speakAutomatically(prompt);
        return;
      }

      final backCommand = value == 'back' ||
          value == 'go back' ||
          value == 'return' ||
          value == 'previous page' ||
          value == 'previous screen' ||
          value == 'go to previous page' ||
          value == 'return to previous page' ||
          value == 'close chat' ||
          compact == 'ተመለስ' ||
          compact == 'ወደኋላ' ||
          compact.contains('ወደኋላተመለስ') ||
          compact.contains('ወደቀድሞውገጽተመለስ') ||
          compact.contains('ውይይቱንዝጋ');
      if (backCommand) {
        await _stopReading();

        if (!mounted) return;

        final response =
            _am ? 'ወደ ቀድሞው ገጽ እመለሳለሁ።' : 'I am returning to the previous page.';

        try {
          await _speakAutomatically(response);
        } catch (_) {
          // Continue navigation even if speech fails.
        }

        if (!mounted) return;

        Navigator.of(context).pop();
        return;
      }

      final helpCommand = value == 'help' ||
          value == 'what can i say' ||
          compact.contains('እርዳታ');
      if (helpCommand) {
        final help = _am
            ? 'መልዕክቶችን አንብብ፣ የመጨረሻውን መልዕክት አንብብ፣ መልዕክት ላክ፣ መልስ ስጥ፣ ድምፅ መልዕክት ለመቅረጽ በስክሪኑ ላይ ተጭነው ይያዙና ሲጨርሱ ይልቀቁ፣ አረጋግጥ፣ ሰርዝ፣ አቁም ወይም ተመለስ ይበሉ።'
            : 'Say read messages, read the latest message, send message, or reply. To record a voice message, press and hold anywhere in the conversation, then release when finished. Preview it and tap Send. Say confirm, cancel, stop reading, or go back.';
        setState(() => _voiceStatus = help);
        _showMessage(help);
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
      _showMessage(
        'Speech playback failed: $error',
        announce: false,
      );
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
        _showMessage(
          'Message sent, but speech playback failed: $speechError',
          announce: false,
        );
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

  void _showMessage(
    String message, {
    bool announce = true,
  }) {
    if (!mounted || message.trim().isEmpty) return;

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message)),
      );

    if (announce) {
      unawaited(_speakAutomatically(message));
    }
  }

  void _reload() {
    setState(() {
      _isLoading = true;
    });

    widget.service.openChat(widget.chat.id);
  }

  String _amharicNumber(int number) {
    const smallNumbers = [
      'ዜሮ',
      'አንድ',
      'ሁለት',
      'ሶስት',
      'አራት',
      'አምስት',
      'ስድስት',
      'ሰባት',
      'ስምንት',
      'ዘጠኝ',
      'አስር',
      'አስራ አንድ',
      'አስራ ሁለት',
      'አስራ ሶስት',
      'አስራ አራት',
      'አስራ አምስት',
      'አስራ ስድስት',
      'አስራ ሰባት',
      'አስራ ስምንት',
      'አስራ ዘጠኝ',
    ];

    const tens = [
      '',
      '',
      'ሃያ',
      'ሰላሳ',
      'አርባ',
      'ሃምሳ',
      'ስሳ',
      'ሰባ',
      'ሰማንያ',
      'ዘጠና',
    ];

    if (number < 0) return 'ማይነስ ${_amharicNumber(-number)}';

    if (number < 20) return smallNumbers[number];

    if (number < 100) {
      final remainder = number % 10;
      return remainder == 0
          ? tens[number ~/ 10]
          : '${tens[number ~/ 10]} ${smallNumbers[remainder]}';
    }

    if (number < 1000) {
      final hundreds = number ~/ 100;
      final remainder = number % 100;
      final prefix = hundreds == 1 ? 'መቶ' : '${_amharicNumber(hundreds)} መቶ';

      return remainder == 0 ? prefix : '$prefix ${_amharicNumber(remainder)}';
    }

    if (number < 10000) {
      final thousands = number ~/ 1000;
      final remainder = number % 1000;
      final prefix = thousands == 1 ? 'ሺህ' : '${_amharicNumber(thousands)} ሺህ';

      return remainder == 0 ? prefix : '$prefix ${_amharicNumber(remainder)}';
    }

    return number.toString();
  }

  String _notificationDateTimeSpeech(int seconds) {
    if (seconds <= 0) return '';

    final date = DateTime.fromMillisecondsSinceEpoch(
      seconds * 1000,
      isUtc: true,
    ).add(const Duration(hours: 3));

    if (_am) {
      const months = [
        'ጃንዋሪ',
        'ፌብሩዋሪ',
        'ማርች',
        'ኤፕሪል',
        'ሜይ',
        'ጁን',
        'ጁላይ',
        'ኦገስት',
        'ሴፕቴምበር',
        'ኦክቶበር',
        'ኖቬምበር',
        'ዲሴምበር',
      ];

      final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;
      final period = date.hour < 12 ? 'ጠዋት' : 'ከሰዓት';

      return 'በ${months[date.month - 1]} '
          '${_amharicNumber(date.day)} '
          '${_amharicNumber(date.year)} ዓመት፣ '
          '$period ${_amharicNumber(hour)} ሰዓት '
          '${_amharicNumber(date.minute)} ደቂቃ።';
    }

    const months = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];

    final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;
    final minute = date.minute.toString().padLeft(2, '0');
    final period = date.hour < 12 ? 'AM' : 'PM';

    return '${months[date.month - 1]} ${date.day}, '
        '${date.year} at $hour:$minute $period.';
  }

  String _timeLabel(int seconds) {
    if (seconds <= 0) return '';

    final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);

    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');

    return '$hour:$minute';
  }

  bool _shouldShowDateSeparator(int displayIndex) {
    final messageIndex = _messages.length - 1 - displayIndex;

    if (messageIndex < 0 || messageIndex >= _messages.length) {
      return false;
    }

    final current = DateTime.fromMillisecondsSinceEpoch(
      _messages[messageIndex].date * 1000,
    ).toLocal();

    if (messageIndex == 0) return true;

    final older = DateTime.fromMillisecondsSinceEpoch(
      _messages[messageIndex - 1].date * 1000,
    ).toLocal();

    return current.year != older.year ||
        current.month != older.month ||
        current.day != older.day;
  }

  String _dateSeparatorLabel(int seconds) {
    if (seconds <= 0) return '';

    final date = DateTime.fromMillisecondsSinceEpoch(
      seconds * 1000,
    ).toLocal();

    final now = DateTime.now();

    final today = DateTime(now.year, now.month, now.day);
    final messageDay = DateTime(date.year, date.month, date.day);
    final difference = today.difference(messageDay).inDays;

    if (difference == 0) {
      return _am ? 'ዛሬ' : 'Today';
    }

    if (difference == 1) {
      return _am ? 'ትናንት' : 'Yesterday';
    }

    final day = date.day.toString().padLeft(2, '0');
    final month = date.month.toString().padLeft(2, '0');

    return '$day/$month/${date.year}';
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
            onPressed: _isInitializingSpeech ? null : _handleVoiceNavigationTap,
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
              if (_pendingVoicePath != null)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    border: Border.all(
                        color: Theme.of(context).colorScheme.outline),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                          _am ? 'የድምፅ መልዕክት ቅድመ እይታ' : 'Voice message preview'),
                      const SizedBox(height: 6),
                      Text(_am
                          ? 'ለ$_pendingVoiceDurationSeconds ሰከንድ ተቀርጿል። ለማዳመጥ ያጫውቱ።'
                          : 'Recorded for $_pendingVoiceDurationSeconds seconds. Play to preview.'),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _previewPendingVoiceMessage,
                              icon: const Icon(Icons.play_arrow),
                              label: Text(_am ? 'አጫውት' : 'Preview'),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _isSendingVoiceMessage
                                  ? null
                                  : _discardPendingVoiceMessage,
                              icon: const Icon(Icons.delete_outline),
                              label: Text(_am ? 'ሰርዝ' : 'Delete'),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: _isSendingVoiceMessage
                                  ? null
                                  : _sendPendingVoiceMessage,
                              icon: _isSendingVoiceMessage
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2))
                                  : const Icon(Icons.send),
                              label: Text(_am ? 'ላክ' : 'Send'),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: OutlinedButton.icon(
                          onPressed:
                              _isInitializingSpeech || _isProcessingVoiceCommand
                                  ? null
                                  : _handleVoiceNavigationTap,
                          icon: Icon(
                            _isListening ? Icons.mic : Icons.mic_none,
                            color: _isListening ? Colors.red : null,
                          ),
                          label: Text(
                            _isListening
                                ? (_am ? 'ማዳመጥ አቁም' : 'Stop listening')
                                : (_am ? 'የድምፅ ትእዛዝ' : 'Speak a command'),
                          ),
                        ),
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
        onTap: _isInitializingSpeech ||
                _isProcessingVoiceCommand ||
                _isRecordingVoice
            ? null
            : _handleVoiceNavigationTap,
        onLongPressStart: (_) => unawaited(_startHoldVoiceRecording()),
        onLongPressEnd: (_) => unawaited(_finishHoldVoiceRecording()),
        onLongPressCancel: () => unawaited(_finishHoldVoiceRecording()),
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
                      if (_isRecordingVoice)
                        Semantics(
                          liveRegion: true,
                          label: _am
                              ? 'ድምፅ እየቀረጸ ነው። ለማቆም ይልቀቁ።'
                              : 'Recording voice message. Release to stop.',
                          child: Container(
                            width: double.infinity,
                            margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color:
                                  Theme.of(context).colorScheme.errorContainer,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.fiber_manual_record,
                                    color: Colors.red),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(_am
                                      ? 'ድምፅ እየቀረጽኩ ነው — ለማቆም እጅዎን ይልቀቁ'
                                      : 'Recording… release your finger to finish'),
                                ),
                              ],
                            ),
                          ),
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

                            return Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_shouldShowDateSeparator(index))
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 12),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 6,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .surfaceContainerHighest,
                                        borderRadius: BorderRadius.circular(20),
                                      ),
                                      child: Text(
                                        _dateSeparatorLabel(message.date),
                                        style: Theme.of(context)
                                            .textTheme
                                            .labelSmall,
                                      ),
                                    ),
                                  ),
                                GestureDetector(
                                  onDoubleTap: () =>
                                      _selectReplyTarget(message),
                                  child: Align(
                                    alignment: outgoing
                                        ? Alignment.centerRight
                                        : Alignment.centerLeft,
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxWidth:
                                            MediaQuery.sizeOf(context).width *
                                                0.82,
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
                                          borderRadius:
                                              BorderRadius.circular(16),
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
                                                        fontWeight:
                                                            FontWeight.bold,
                                                      ),
                                                ),
                                              ),
                                            if (_isSupportedVisualMedia(
                                                message))
                                              _buildMessageMedia(message),
                                            if (message.text.trim().isNotEmpty)
                                              Align(
                                                alignment: Alignment.centerLeft,
                                                child: SelectableText(
                                                  message.text,
                                                  style: Theme.of(context)
                                                      .textTheme
                                                      .bodyLarge,
                                                ),
                                              ),
                                            if (!_isSupportedVisualMedia(
                                                    message) &&
                                                message.contentType !=
                                                    'messageVoiceNote' &&
                                                message.text.trim().isEmpty)
                                              Align(
                                                alignment: Alignment.centerLeft,
                                                child: Text(
                                                  '(${message.contentType})',
                                                  style: Theme.of(context)
                                                      .textTheme
                                                      .bodyLarge,
                                                ),
                                              ),
                                            if (message.contentType ==
                                                'messageVoiceNote')
                                              Align(
                                                alignment: Alignment.centerLeft,
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    IconButton(
                                                      tooltip: _downloadingVoiceMessageId == message.id
                                                          ? (_am
                                                              ? 'በማውረድ ላይ'
                                                              : 'Downloading voice message')
                                                          : (_playingVoiceMessageId ==
                                                                      message
                                                                          .id &&
                                                                  _isPlayingVoiceMessage
                                                              ? (_am
                                                                  ? 'አቁም'
                                                                  : 'Pause voice message')
                                                              : (_am
                                                                  ? 'የድምፅ መልዕክት አጫውት'
                                                                  : 'Play voice message')),
                                                      onPressed:
                                                          _downloadingVoiceMessageId !=
                                                                  null
                                                              ? null
                                                              : () =>
                                                                  _playVoiceMessage(
                                                                      message),
                                                      icon:
                                                          _downloadingVoiceMessageId ==
                                                                  message.id
                                                              ? const SizedBox(
                                                                  width: 22,
                                                                  height: 22,
                                                                  child: CircularProgressIndicator(
                                                                      strokeWidth:
                                                                          2),
                                                                )
                                                              : Icon(
                                                                  _playingVoiceMessageId ==
                                                                              message
                                                                                  .id &&
                                                                          _isPlayingVoiceMessage
                                                                      ? Icons
                                                                          .pause_circle_filled
                                                                      : Icons
                                                                          .play_circle_fill,
                                                                  size: 30,
                                                                ),
                                                    ),
                                                    Text(
                                                      _am
                                                          ? 'የድምፅ መልዕክት'
                                                          : 'Voice message',
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            if (_timeLabel(message.date)
                                                .isNotEmpty)
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                    top: 4),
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
                                ),
                              ],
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
    _incomingVoiceReplyTimer?.cancel();
    unawaited(_messagesSubscription?.cancel());
    unawaited(_speech.stop());
    unawaited(_tts.stop());
    unawaited(_audioPlayer.dispose());
    unawaited(_voiceRecorder.dispose());
    _messageController.dispose();
    unawaited(_textRecognizer.close());

    super.dispose();
  }
}

class _TelegramVideoPlayer extends StatefulWidget {
  const _TelegramVideoPlayer({
    required this.path,
    required this.isAmharic,
    this.playbackApproved = false,
  });

  final String path;
  final bool isAmharic;
  final bool playbackApproved;

  @override
  State<_TelegramVideoPlayer> createState() => _TelegramVideoPlayerState();
}

class _TelegramVideoPlayerState extends State<_TelegramVideoPlayer> {
  late final VideoPlayerController _controller;
  late final Future<void> _initializeVideo;

  bool _playbackApproved = false;

  @override
  void initState() {
    super.initState();

    _controller = VideoPlayerController.file(File(widget.path));
    _initializeVideo = _controller.initialize();

    if (widget.playbackApproved) {
      _playAfterVoiceApproval();
    }
  }

  @override
  void didUpdateWidget(covariant _TelegramVideoPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (!oldWidget.playbackApproved &&
        widget.playbackApproved) {
      _playAfterVoiceApproval();
    }
  }

  Future<void> _playAfterVoiceApproval() async {
    try {
      await _initializeVideo;

      if (!mounted || !_controller.value.isInitialized) {
        return;
      }

      _playbackApproved = true;
      await _controller.play();

      if (mounted) setState(() {});
    } catch (error) {
      debugPrint('VOICEMATE: Video playback failed: $error');
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _togglePlayback() async {
    if (!_playbackApproved) {
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(
            widget.isAmharic ? 'ቪዲዮ ማጫወት' : 'Play video',
          ),
          content: Text(
            widget.isAmharic
                ? 'ይህን ቪዲዮ ማጫወት ይፈልጋሉ?'
                : 'Would you like to play this video?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(
                widget.isAmharic ? 'አይ' : 'No',
              ),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(
                widget.isAmharic ? 'አዎ' : 'Yes',
              ),
            ),
          ],
        ),
      );

      if (approved != true || !mounted) return;
      _playbackApproved = true;
    }

    if (_controller.value.isPlaying) {
      await _controller.pause();
    } else {
      await _controller.play();
    }

    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<void>(
      future: _initializeVideo,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Padding(
            padding: EdgeInsets.all(16),
            child: Center(
              child: CircularProgressIndicator(),
            ),
          );
        }

        if (snapshot.hasError || !_controller.value.isInitialized) {
          return Text(
            widget.isAmharic
                ? 'ቪዲዮውን መክፈት አልተቻለም።'
                : 'Could not open this video.',
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: AspectRatio(
                aspectRatio: _controller.value.aspectRatio,
                child: VideoPlayer(_controller),
              ),
            ),
            Row(
              children: [
                IconButton(
                  tooltip: _controller.value.isPlaying
                      ? (widget.isAmharic ? 'ለአፍታ አቁም' : 'Pause video')
                      : (widget.isAmharic ? 'ቪዲዮ አጫውት' : 'Play video'),
                  onPressed: _togglePlayback,
                  icon: Icon(
                    _controller.value.isPlaying
                        ? Icons.pause_circle
                        : Icons.play_circle,
                    size: 38,
                  ),
                ),
                Text(
                  widget.isAmharic ? 'ቪዲዮ ማጫወት' : 'Play video',
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}
