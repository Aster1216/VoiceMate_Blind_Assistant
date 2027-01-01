import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:io' as io;
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:handy_tdlib_next/handy_tdlib_next.dart';
import 'package:path_provider/path_provider.dart';

enum TdlibAuthStep {
  initializing,
  phoneNumber,
  code,
  password,
  emailAddress,
  emailCode,
  registration,
  otherDeviceConfirmation,
  ready,
  closed,
  error,
}

/// Basic information about a Telegram conversation.
class TelegramChat {
  const TelegramChat({
    required this.id,
    required this.title,
    required this.unreadCount,
    this.lastMessageText = '',
    this.rawData = const {},
  });

  final int id;
  final String title;
  final int unreadCount;
  final String lastMessageText;
  final Map<String, dynamic> rawData;

  factory TelegramChat.fromMap(Map<String, dynamic> json) {
    return TelegramChat(
      id: (json['id'] as num?)?.toInt() ?? 0,
      title: json['title'] as String? ?? 'Unknown chat',
      unreadCount: (json['unread_count'] as num?)?.toInt() ?? 0,
      lastMessageText: _extractMessageText(json['last_message']),
      rawData: Map<String, dynamic>.from(json),
    );
  }

  TelegramChat copyWith({
    String? title,
    int? unreadCount,
    String? lastMessageText,
    Map<String, dynamic>? rawData,
  }) {
    return TelegramChat(
      id: id,
      title: title ?? this.title,
      unreadCount: unreadCount ?? this.unreadCount,
      lastMessageText: lastMessageText ?? this.lastMessageText,
      rawData: rawData ?? this.rawData,
    );
  }

  static String _extractMessageText(dynamic message) {
    if (message is! Map) return '';

    final content = message['content'];
    if (content is! Map) return '';

    final type = content['@type'];

    if (type == 'messageText') {
      final formattedText = content['text'];
      if (formattedText is Map) {
        return formattedText['text'] as String? ?? '';
      }
    }

    if (type == 'messagePhoto') return 'Photo';
    if (type == 'messageVideo') return 'Video';
    if (type == 'messageVoiceNote') return 'Voice message';
    if (type == 'messageAudio') return 'Audio';
    if (type == 'messageDocument') return 'Document';
    if (type == 'messageSticker') return 'Sticker';
    if (type == 'messageAnimation') return 'GIF';
    if (type == 'messageLocation') return 'Location';
    if (type == 'messageContact') return 'Contact';

    return '';
  }
}

/// Basic information about a saved Telegram contact.
class TelegramContact {
  const TelegramContact({
    required this.id,
    required this.name,
  });

  final int id;
  final String name;
}

/// A message displayed inside a Telegram conversation.
class TelegramMessage {
  const TelegramMessage({
    required this.id,
    required this.chatId,
    required this.date,
    required this.isOutgoing,
    required this.text,
    required this.contentType,
    this.senderName = '',
    this.rawData = const {},
  });

  final int id;
  final int chatId;
  final int date;
  final bool isOutgoing;
  final String text;
  final String contentType;
  final String senderName;
  final Map<String, dynamic> rawData;

  TelegramMessage copyWith({String? senderName}) {
    return TelegramMessage(
      id: id,
      chatId: chatId,
      date: date,
      isOutgoing: isOutgoing,
      text: text,
      contentType: contentType,
      senderName: senderName ?? this.senderName,
      rawData: rawData,
    );
  }

  factory TelegramMessage.fromMap(Map<String, dynamic> json) {
    final content = json['content'];
    final contentMap =
        content is Map<String, dynamic> ? content : <String, dynamic>{};

    final contentType = contentMap['@type'] as String? ?? 'unknown';

    var messageText = '';

    if (contentType == 'messageText') {
      final formatted = contentMap['text'];

      if (formatted is Map<String, dynamic>) {
        messageText = formatted['text'] as String? ?? '';
      }
    } else {
      messageText = switch (contentType) {
        'messagePhoto' => 'Photo',
        'messageVideo' => 'Video',
        'messageVoiceNote' => 'Voice message',
        'messageAudio' => 'Audio',
        'messageDocument' => 'Document',
        'messageSticker' => 'Sticker',
        'messageAnimation' => 'GIF',
        'messageLocation' => 'Location',
        'messageContact' => 'Contact',
        'messagePoll' => 'Poll',
        'messageCall' => 'Call',
        _ => 'Unsupported message',
      };
    }

    // Do not convert Telegram user IDs or chat IDs into spoken names.
    final isOutgoing = json['is_outgoing'] as bool? ?? false;

    return TelegramMessage(
      id: (json['id'] as num?)?.toInt() ?? 0,
      chatId: (json['chat_id'] as num?)?.toInt() ?? 0,
      date: (json['date'] as num?)?.toInt() ?? 0,
      isOutgoing: isOutgoing,
      text: messageText,
      contentType: contentType,
      senderName: isOutgoing ? 'You' : '',
      rawData: Map<String, dynamic>.from(json),
    );
  }
}

class TdlibService {
  TdlibService();

  static const int _apiId = int.fromEnvironment('TELEGRAM_API_ID');
  static const String _apiHash = String.fromEnvironment('TELEGRAM_API_HASH');

  static const FlutterSecureStorage _secureStorage = FlutterSecureStorage();

  static const String _databaseKeyName = 'voicemate_tdlib_database_key';
  static const String _getChatsExtra = 'voicemate_initial_chat_list';

  final StreamController<String> _statusController =
      StreamController<String>.broadcast();

  final StreamController<TdlibAuthStep> _authStepController =
      StreamController<TdlibAuthStep>.broadcast();

  final StreamController<List<TelegramChat>> _chatsController =
      StreamController<List<TelegramChat>>.broadcast();

  final StreamController<List<TelegramMessage>> _messagesController =
      StreamController<List<TelegramMessage>>.broadcast();

  final Map<int, TelegramChat> _chatCache = {};
  final Map<int, List<TelegramMessage>> _messagesByChat = {};

  final Map<String, int> _pendingHistoryRequests = {};
  final Set<int> _historyLoadingChats = <int>{};
  final Map<String, int> _pendingHistoryLimits = {};

  final Map<String, Completer<List<TelegramMessage>>> _pendingUnreadRequests =
      {};

  final Map<String, int> _pendingUserRequests = {};

  final Map<String, Completer<List<int>>> _pendingContactListRequests = {};

  final Map<String, Completer<List<int>>> _pendingAddContactRequests = {};

  final Map<String, Completer<TelegramMessage>> _pendingSendRequests = {};
  final Map<String, Completer<void>> _pendingLeaveRequests = {};

  // NEW: Tracks files currently being downloaded from Telegram.
  final Map<String, Completer<String>> _pendingFileDownloads = {};

  final Map<int, String> _userNames = {};
  final Map<int, Completer<void>> _userNameWaiters = {};

  List<int> _chatOrder = [];

  Stream<String> get statusStream => _statusController.stream;

  Stream<TdlibAuthStep> get authStepStream => _authStepController.stream;

  Stream<List<TelegramChat>> get chatsStream => _chatsController.stream;

  Stream<List<TelegramMessage>> get messagesStream =>
      _messagesController.stream;

  List<TelegramMessage> messagesForChat(int chatId) =>
      List<TelegramMessage>.unmodifiable(
        _messagesByChat[chatId] ?? const [],
      );

  List<TelegramChat> get currentChats => _orderedChats();

  String currentStatus = 'Not connected';

  TdlibAuthStep currentAuthStep = TdlibAuthStep.initializing;

  int? _clientId;
  Timer? _receiveTimer;

  bool _started = false;
  bool _parametersSent = false;
  bool _chatLoadRequested = false;

  Completer<void>? _chatListLoadCompleter;

  void _setStatus(String status) {
    currentStatus = status;

    if (!_statusController.isClosed) {
      _statusController.add(status);
    }
  }

  void _setAuthStep(TdlibAuthStep step) {
    currentAuthStep = step;

    if (!_authStepController.isClosed) {
      _authStepController.add(step);
    }
  }

  Future<void> start() async {
    if (_started) return;

    if (_apiId == 0 || _apiHash.isEmpty) {
      _setAuthStep(TdlibAuthStep.error);

      throw Exception(
        'Telegram API credentials are missing. '
        'Check your Dart defines.',
      );
    }

    _setAuthStep(TdlibAuthStep.initializing);
    _setStatus('Initializing Telegram...');

    // TDLib plugin initialization happens in main.dart.
    _clientId = TdPlugin.instance.tdCreateClientId();

    debugPrint('VOICEMATE TDLib: Login client ID = $_clientId');

    _started = true;

    TdPlugin.instance.tdSend(
      _clientId!,
      '{"@type":"getAuthorizationState"}',
    );

    debugPrint('VOICEMATE TDLib: Requested authorization state.');

    _receiveTimer = Timer.periodic(
      const Duration(milliseconds: 100),
      (_) => _receiveUpdate(),
    );

    _setStatus('Waiting for Telegram authorization...');
  }

  Future<void> logOut() async {
    if (!_started || _clientId == null) {
      return;
    }

    _setStatus('Logging out of Telegram...');

    TdPlugin.instance.tdSend(
      _clientId!,
      '{"@type":"logOut"}',
    );
  }

  void _receiveUpdate() {
    try {
      final raw = TdPlugin.instance.tdReceive(0.05);

      if (raw == null || raw.isEmpty) return;

      final Map<String, dynamic> json = jsonDecode(raw) as Map<String, dynamic>;

      final type = json['@type'];

      if (type == 'error') {
        final message = json['message'] ?? 'Unknown Telegram error';
        final extra = json['@extra'];

        if (extra is String) {
          // Release a chat-history loading sequence if TDLib rejects a request.
          final failedChatId = _pendingHistoryRequests.remove(extra);
          _pendingHistoryLimits.remove(extra);

          if (failedChatId != null) {
            _historyLoadingChats.remove(failedChatId);
            debugPrint(
              'VOICEMATE: History loading failed for chat $failedChatId: $message',
            );
          }

          // Handle failed text-message requests.
          final sendCompleter = _pendingSendRequests.remove(extra);

          if (sendCompleter != null && !sendCompleter.isCompleted) {
            sendCompleter.completeError(
              StateError(message.toString()),
            );
          }

          final leaveCompleter = _pendingLeaveRequests.remove(extra);
          if (leaveCompleter != null && !leaveCompleter.isCompleted) {
            leaveCompleter.completeError(StateError(message.toString()));
          }

          // NEW: Handle failed file-download requests.
          final downloadCompleter = _pendingFileDownloads.remove(extra);

          if (downloadCompleter != null && !downloadCompleter.isCompleted) {
            downloadCompleter.completeError(
              StateError(message.toString()),
            );
          }

          // Handle failed getContacts requests.
          final contactListCompleter =
              _pendingContactListRequests.remove(extra);

          if (contactListCompleter != null &&
              !contactListCompleter.isCompleted) {
            contactListCompleter.completeError(
              StateError(message.toString()),
            );
          }

          // Handle failed addContact requests.
          final addContactCompleter = _pendingAddContactRequests.remove(extra);

          if (addContactCompleter != null && !addContactCompleter.isCompleted) {
            addContactCompleter.completeError(
              StateError(message.toString()),
            );
          }
        }

        debugPrint('VOICEMATE TDLib error: $message');

        // Do not mark an already-authorized account as
        // disconnected because an ordinary request failed.
        _setStatus('Telegram request error: $message');
        return;
      }

      // Complete successful leaveChat requests.
      if (type == 'ok' && json['@extra'] is String) {
        final extra = json['@extra'] as String;
        final completer = _pendingLeaveRequests.remove(extra);

        if (completer != null && !completer.isCompleted) {
          completer.complete();
        }
      }

      // Handle ordinary Telegram chat updates.
      _handleChatUpdate(json);

      // Handle the initial chat-list response.
      if (type == 'chats' && json['@extra'] == _getChatsExtra) {
        _handleInitialChatsResponse(json);
      }

      // Handle requested message history.
      if (type == 'messages') {
        _handleMessagesResponse(json);
      }

      // A successful sendMessage request returns a message object.
      if (type == 'message' && json['@extra'] is String) {
        _handleSendMessageResponse(json);
      }

      // NEW: Handle the file response returned by downloadFile.
      if (type == 'file' && json['@extra'] is String) {
        _handleDownloadedFileResponse(json);
      }

      if (type == 'user') {
        _handleUserResponse(json);
      }

      if (type == 'users' && json['@extra'] is String) {
        final extra = json['@extra'] as String;
        final completer = _pendingContactListRequests.remove(extra);

        if (completer != null && !completer.isCompleted) {
          final rawIds = json['user_ids'];

          final ids = rawIds is List
              ? rawIds.whereType<num>().map((id) => id.toInt()).toList()
              : <int>[];

          completer.complete(ids);
        }
      }

      if (type == 'importedContacts' && json['@extra'] is String) {
        final extra = json['@extra'] as String;
        final completer = _pendingAddContactRequests.remove(extra);

        if (completer != null && !completer.isCompleted) {
          final rawIds = json['user_ids'];

          final ids = rawIds is List
              ? rawIds.whereType<num>().map((id) => id.toInt()).toList()
              : <int>[];

          completer.complete(ids);
        }
      }

      if (type == 'updateUser') {
        _handleUserUpdate(json);
      }

      // Keep the visible conversation up to date.
      if (type == 'updateNewMessage') {
        _handleNewMessage(json);
      }

      if (type == 'updateAuthorizationState') {
        final object = convertMapToObject(json);

        if (object is UpdateAuthorizationState) {
          unawaited(
            _handleAuthorizationState(object.authorizationState),
          );
        }
      }
    } catch (error, stackTrace) {
      debugPrint('VOICEMATE TDLib receive error: $error');
      debugPrint('$stackTrace');

      _setStatus('TDLib receive error: $error');
    }
  }

  Future<void> _handleAuthorizationState(
    AuthorizationState state,
  ) async {
    if (state is AuthorizationStateWaitTdlibParameters) {
      if (_parametersSent) return;

      _parametersSent = true;

      _setAuthStep(TdlibAuthStep.initializing);
      _setStatus('Configuring Telegram...');

      await _sendTdlibParameters();
    } else if (state is AuthorizationStateWaitPhoneNumber) {
      _setAuthStep(TdlibAuthStep.phoneNumber);
      _setStatus('Please enter your Telegram phone number.');
    } else if (state is AuthorizationStateWaitCode) {
      _setAuthStep(TdlibAuthStep.code);
      _setStatus('Enter the Telegram verification code.');
    } else if (state is AuthorizationStateWaitPassword) {
      _setAuthStep(TdlibAuthStep.password);

      _setStatus(
        'Enter your Telegram two-step verification password. '
        'Hint: ${state.passwordHint}',
      );
    } else if (state is AuthorizationStateReady) {
      _setAuthStep(TdlibAuthStep.ready);
      _setStatus('Telegram connected successfully!');

      // Load chats only once when authorization succeeds.
      if (!_chatLoadRequested) {
        _chatLoadRequested = true;
        refreshChats();
      }
    } else if (state is AuthorizationStateWaitEmailAddress) {
      _setAuthStep(TdlibAuthStep.emailAddress);
      _setStatus('Telegram requires an email address.');
    } else if (state is AuthorizationStateWaitEmailCode) {
      _setAuthStep(TdlibAuthStep.emailCode);
      _setStatus('Telegram requires an email verification code.');
    } else if (state is AuthorizationStateWaitRegistration) {
      _setAuthStep(TdlibAuthStep.registration);
      _setStatus('Telegram requires account registration.');
    } else if (state is AuthorizationStateWaitOtherDeviceConfirmation) {
      _setAuthStep(TdlibAuthStep.otherDeviceConfirmation);
      _setStatus('Confirm Telegram login on your other device.');
    } else if (state is AuthorizationStateClosed) {
      _setAuthStep(TdlibAuthStep.closed);
      _setStatus('Telegram connection closed.');

      // Stop the old client's receive loop.
      _receiveTimer?.cancel();
      _receiveTimer = null;

      // Allow start() to create a fresh TDLib client.
      _clientId = null;
      _started = false;
      _parametersSent = false;
      _chatLoadRequested = false;

      // Clear cached Telegram data from the current session.
      _chatCache.clear();
      _chatOrder.clear();
      _messagesByChat.clear();

      _pendingHistoryRequests.clear();
      _pendingHistoryLimits.clear();
      _historyLoadingChats.clear();

      _userNames.clear();

      // Notify screens that the old session's data is no longer available.
      _chatsController.add([]);
      _messagesController.add([]);
    } else if (state is AuthorizationStateClosing) {
      _setStatus('Closing Telegram connection...');
    } else if (state is AuthorizationStateLoggingOut) {
      _setStatus('Logging out of Telegram...');
    }
  }

  Future<void> _sendTdlibParameters() async {
    final appDirectory = await getApplicationSupportDirectory();

    final databaseDirectory = Directory(
      '${appDirectory.path}/telegram_database',
    );

    final filesDirectory = Directory(
      '${appDirectory.path}/telegram_files',
    );

    await databaseDirectory.create(recursive: true);
    await filesDirectory.create(recursive: true);

    String? databaseKey = await _secureStorage.read(
      key: _databaseKeyName,
    );

    if (databaseKey == null) {
      final random = Random.secure();

      databaseKey = List<int>.generate(
        32,
        (_) => random.nextInt(256),
      )
          .map(
            (byte) => byte.toRadixString(16).padLeft(2, '0'),
          )
          .join();

      await _secureStorage.write(
        key: _databaseKeyName,
        value: databaseKey,
      );
    }

    final parameters = SetTdlibParameters(
      useTestDc: false,
      databaseDirectory: databaseDirectory.path,
      filesDirectory: filesDirectory.path,
      databaseEncryptionKey: databaseKey,
      useFileDatabase: true,
      useChatInfoDatabase: true,
      useMessageDatabase: true,
      useSecretChats: false,
      apiId: _apiId,
      apiHash: _apiHash,
      systemLanguageCode: 'en',
      deviceModel: 'Android device',
      systemVersion: Platform.operatingSystemVersion,
      applicationVersion: '1.0.0',
    );

    TdPlugin.instance.tdSend(
      _clientId!,
      parameters.toString(),
    );

    _setStatus('Telegram parameters submitted.');
  }

  /// Requests the latest messages for [chatId].
  ///
  /// Results are emitted on [messagesStream]. The UI should listen to that
  /// stream and display only messages whose chatId matches the open chat.
  void openChat(int chatId, {int limit = 100}) {
    debugPrint(
      'VOICEMATE HISTORY: openChat called. '
      'Chat=$chatId, auth=$currentAuthStep, client=$_clientId',
    );

    if (_clientId == null || currentAuthStep != TdlibAuthStep.ready) {
      _setStatus('Connect Telegram before opening a conversation.');
      return;
    }

    // Prevent multiple history-loading sequences for the same chat.
    if (!_historyLoadingChats.add(chatId)) {
      return;
    }

    _messagesByChat.putIfAbsent(chatId, () => []);
    _publishMessages(chatId);

    _setStatus('Loading conversation history...');

    _requestChatHistory(
      chatId,
      fromMessageId: 0,
      offset: 0,
      limit: limit.clamp(1, 100),
    );
  }

  void _requestChatHistory(
    int chatId, {
    required int fromMessageId,
    required int offset,
    required int limit,
  }) {
    if (_clientId == null || currentAuthStep != TdlibAuthStep.ready) {
      return;
    }

    final extra =
        'voicemate_history_${chatId}_${DateTime.now().microsecondsSinceEpoch}';

    _pendingHistoryRequests[extra] = chatId;
    _pendingHistoryLimits[extra] = limit;

    debugPrint(
      'VOICEMATE HISTORY: Sending getChatHistory. '
      'Chat=$chatId, from=$fromMessageId, limit=$limit',
    );

    TdPlugin.instance.tdSend(
      _clientId!,
      jsonEncode({
        '@type': 'getChatHistory',
        'chat_id': chatId,
        'from_message_id': fromMessageId,
        'offset': offset,
        'limit': limit,
        'only_local': false,
        '@extra': extra,
      }),
    );
  }

  /// Sends a plain-text message to an already-open Telegram chat.
  ///
  /// The caller must obtain explicit user confirmation before calling this.
  /// If [replyToMessageId] is supplied, TDLib sends it as a reply.
  Future<TelegramMessage> sendTextMessage({
    required int chatId,
    required String text,
    int? replyToMessageId,
  }) async {
    final messageText = text.trim();

    if (messageText.isEmpty) {
      throw ArgumentError('Message text cannot be empty.');
    }

    if (_clientId == null || currentAuthStep != TdlibAuthStep.ready) {
      throw StateError('Connect Telegram before sending a message.');
    }

    final extra =
        'voicemate_send_${chatId}_${DateTime.now().microsecondsSinceEpoch}';

    final completer = Completer<TelegramMessage>();
    _pendingSendRequests[extra] = completer;

    final request = <String, dynamic>{
      '@type': 'sendMessage',
      'chat_id': chatId,
      'topic_id': null,
      'options': null,
      'reply_markup': null,
      'input_message_content': {
        '@type': 'inputMessageText',
        'text': {
          '@type': 'formattedText',
          'text': messageText,
          'entities': <dynamic>[],
        },
        'clear_draft': true,
      },
      '@extra': extra,
    };

    if (replyToMessageId != null && replyToMessageId > 0) {
      request['reply_to'] = {
        '@type': 'inputMessageReplyToMessage',
        'message_id': replyToMessageId,
        'quote': null,
        'checklist_task_id': 0,
      };
    } else {
      request['reply_to'] = null;
    }

    try {
      TdPlugin.instance.tdSend(_clientId!, jsonEncode(request));

      _setStatus('Sending Telegram message...');

      return await completer.future.timeout(
        const Duration(seconds: 30),
        onTimeout: () {
          _pendingSendRequests.remove(extra);
          throw TimeoutException(
            'Telegram did not confirm the message send.',
          );
        },
      );
    } catch (_) {
      _pendingSendRequests.remove(extra);
      rethrow;
    }
  }

  /// Sends a recorded audio file as a Telegram voice note.
  ///
  /// The recording should be an OGG file encoded with Opus.
  /// The caller must obtain explicit user confirmation before calling this.
  ///
  /// If [replyToMessageId] is provided, the voice note is sent as a reply.
  Future<TelegramMessage> sendVoiceMessage({
    required int chatId,
    required String filePath,
    required int durationSeconds,
    int? replyToMessageId,
  }) async {
    if (_clientId == null || currentAuthStep != TdlibAuthStep.ready) {
      throw StateError(
        'Connect Telegram before sending a voice message.',
      );
    }

    if (durationSeconds < 1) {
      throw ArgumentError(
        'Voice message must be at least one second long.',
      );
    }

    final path = filePath.trim();

    if (path.isEmpty) {
      throw ArgumentError(
        'Voice recording path cannot be empty.',
      );
    }

    final recordingFile = io.File(path);

    if (!await recordingFile.exists()) {
      throw StateError(
        'The recorded voice file could not be found.',
      );
    }

    final fileSize = await recordingFile.length();

    if (fileSize == 0) {
      throw StateError(
        'The recorded voice file is empty.',
      );
    }

    final extra = 'voicemate_voice_send_${chatId}_'
        '${DateTime.now().microsecondsSinceEpoch}';

    final completer = Completer<TelegramMessage>();

    _pendingSendRequests[extra] = completer;

    final request = <String, dynamic>{
      '@type': 'sendMessage',
      'chat_id': chatId,
      'topic_id': null,
      'options': null,
      'reply_markup': null,
      'input_message_content': {
        '@type': 'inputMessageVoiceNote',
        'voice_note': {
          '@type': 'inputFileLocal',
          'path': path,
        },
        'duration': durationSeconds,
        'waveform': '',
        'caption': null,
        'self_destruct_type': null,
      },
      '@extra': extra,
    };

    if (replyToMessageId != null && replyToMessageId > 0) {
      request['reply_to'] = {
        '@type': 'inputMessageReplyToMessage',
        'message_id': replyToMessageId,
        'quote': null,
        'checklist_task_id': 0,
      };
    } else {
      request['reply_to'] = null;
    }

    try {
      _setStatus('Sending Telegram voice message...');

      debugPrint(
        'VOICEMATE: Sending voice note to chat $chatId.',
      );

      TdPlugin.instance.tdSend(
        _clientId!,
        jsonEncode(request),
      );

      final message = await completer.future.timeout(
        const Duration(seconds: 90),
        onTimeout: () {
          _pendingSendRequests.remove(extra);

          throw TimeoutException(
            'Telegram did not confirm the voice message send.',
          );
        },
      );

      _setStatus('Telegram voice message sent.');

      debugPrint(
        'VOICEMATE: Voice message sent successfully. '
        'Message ID: ${message.id}',
      );

      return message;
    } catch (error) {
      _pendingSendRequests.remove(extra);

      debugPrint(
        'VOICEMATE: Voice message sending failed: $error',
      );

      rethrow;
    }
  }

  void _handleSendMessageResponse(Map<String, dynamic> json) {
    final extra = json['@extra'];

    if (extra is! String) return;

    final completer = _pendingSendRequests.remove(extra);

    if (completer == null || completer.isCompleted) return;

    try {
      final message = TelegramMessage.fromMap(json);

      final messages = _messagesByChat[message.chatId];

      if (messages != null &&
          !messages.any((existing) => existing.id == message.id)) {
        messages.add(message);
        messages.sort((a, b) => a.date.compareTo(b.date));
        _publishMessages(message.chatId);
      }

      _setStatus('Telegram message sent.');
      completer.complete(message);
    } catch (error) {
      completer.completeError(error);
    }
  }

  void _handleMessagesResponse(Map<String, dynamic> json) {
    final extra = json['@extra'];

    if (extra is! String) return;

    final chatId = _pendingHistoryRequests.remove(extra);
    final unreadCompleter = _pendingUnreadRequests.remove(extra);
    final requestedLimit = _pendingHistoryLimits.remove(extra);

    if (chatId == null) return;

    final rawMessages = json['messages'];
    final parsed = <TelegramMessage>[];

    if (rawMessages is List) {
      for (final item in rawMessages) {
        if (item is Map<String, dynamic>) {
          parsed.add(TelegramMessage.fromMap(item));
        }
      }
    }

    parsed.sort((a, b) => a.date.compareTo(b.date));

    // Preserve the existing unread-message handling.
    if (unreadCompleter != null) {
      final chat = _chatCache[chatId];

      final lastReadId =
          (chat?.rawData['last_read_inbox_message_id'] as num?)?.toInt();

      final incoming = parsed.where((message) => !message.isOutgoing).toList();

      List<TelegramMessage> unread;

      if (lastReadId != null && lastReadId > 0) {
        unread = incoming.where((message) => message.id > lastReadId).toList();
      } else {
        final count = chat?.unreadCount ?? 0;

        unread = count <= 0
            ? <TelegramMessage>[]
            : incoming.length <= count
                ? incoming
                : incoming.sublist(incoming.length - count);
      }

      unreadCompleter.complete(unread);
      return;
    }

    // Merge messages instead of replacing the existing cache.
    final existing = _messagesByChat.putIfAbsent(
      chatId,
      () => <TelegramMessage>[],
    );

    final knownIds = existing.map((message) => message.id).toSet();
    var addedCount = 0;

    for (final message in parsed) {
      if (knownIds.add(message.id)) {
        existing.add(message);
        addedCount++;
      }
    }

    existing.sort((a, b) => a.date.compareTo(b.date));

    _publishMessages(chatId);

    debugPrint(
      'VOICEMATE: Loaded ${parsed.length} more messages '
      'for chat $chatId. Total: ${existing.length}.',
    );

    // Request the next older batch only when this page made progress.
    if (requestedLimit != null &&
        parsed.length >= requestedLimit &&
        parsed.isNotEmpty &&
        addedCount > 0 &&
        parsed.first.id > 0) {
      final oldestMessageId = parsed.first.id;

      _requestChatHistory(
        chatId,
        fromMessageId: oldestMessageId,
        offset: -1,
        limit: requestedLimit,
      );
    } else {
      _historyLoadingChats.remove(chatId);

      _setStatus('Loaded ${existing.length} messages.');

      debugPrint(
        'VOICEMATE: Finished loading available history for chat $chatId.',
      );
    }
  }

  /// Downloads the original photo attached to a Telegram message.
  Future<String> downloadPhoto(TelegramMessage message) async {
    if (message.contentType != 'messagePhoto') {
      throw ArgumentError('The selected message is not a photo.');
    }

    final content = message.rawData['content'];
    if (content is! Map) {
      throw StateError('Photo content is missing.');
    }

    final photo = content['photo'];
    if (photo is! Map) {
      throw StateError('Telegram photo information is missing.');
    }

    final sizes = photo['sizes'];
    if (sizes is! List || sizes.isEmpty) {
      throw StateError('No photo sizes are available.');
    }

    // Choose the largest available original-quality photo.
    final validSizes = sizes.whereType<Map>().toList();

    if (validSizes.isEmpty) {
      throw StateError('No downloadable photo size was found.');
    }

    validSizes.sort((a, b) {
      final aWidth = (a['width'] as num?)?.toInt() ?? 0;
      final aHeight = (a['height'] as num?)?.toInt() ?? 0;
      final bWidth = (b['width'] as num?)?.toInt() ?? 0;
      final bHeight = (b['height'] as num?)?.toInt() ?? 0;

      return (bWidth * bHeight).compareTo(aWidth * aHeight);
    });

    final file = validSizes.first['photo'];

    if (file is! Map) {
      throw StateError('The Telegram photo file is missing.');
    }

    return _downloadTelegramFile(
      message: message,
      file: file,
      mediaName: 'photo',
    );
  }

  /// Downloads the animated GIF attached to a Telegram message.
  Future<String> downloadAnimation(TelegramMessage message) async {
    if (message.contentType != 'messageAnimation') {
      throw ArgumentError('The selected message is not an animation.');
    }

    final content = message.rawData['content'];
    if (content is! Map) {
      throw StateError('GIF content is missing.');
    }

    final animation = content['animation'];
    if (animation is! Map) {
      throw StateError('Telegram animation information is missing.');
    }

    final file = animation['animation'];

    if (file is! Map) {
      throw StateError('The Telegram GIF file is missing.');
    }

    return _downloadTelegramFile(
      message: message,
      file: file,
      mediaName: 'gif',
    );
  }

  /// Downloads a Telegram sticker, if the message contains one.
  Future<String> downloadSticker(TelegramMessage message) async {
    if (message.contentType != 'messageSticker') {
      throw ArgumentError('The selected message is not a sticker.');
    }

    final content = message.rawData['content'];
    if (content is! Map) {
      throw StateError('Sticker content is missing.');
    }

    final sticker = content['sticker'];
    if (sticker is! Map) {
      throw StateError('Telegram sticker information is missing.');
    }

    final file = sticker['sticker'];

    if (file is! Map) {
      throw StateError('The Telegram sticker file is missing.');
    }

    return _downloadTelegramFile(
      message: message,
      file: file,
      mediaName: 'sticker',
    );
  }

  /// Downloads a received Telegram video.
  Future<String> downloadVideo(TelegramMessage message) async {
    if (message.contentType != 'messageVideo') {
      throw ArgumentError('The selected message is not a video.');
    }

    final content = message.rawData['content'];

    if (content is! Map) {
      throw StateError('Video content is missing.');
    }

    final videoInfo = content['video'];

    if (videoInfo is! Map) {
      throw StateError('Telegram video information is missing.');
    }

    final file = videoInfo['video'];

    if (file is! Map) {
      throw StateError('The Telegram video file is missing.');
    }

    return _downloadTelegramFile(
      message: message,
      file: file,
      mediaName: 'video',
    );
  }

  /// Shared Telegram file downloader for photos, GIFs and stickers.
  Future<String> _downloadTelegramFile({
    required TelegramMessage message,
    required Map file,
    required String mediaName,
  }) async {
    if (_clientId == null || currentAuthStep != TdlibAuthStep.ready) {
      throw StateError('Connect Telegram before downloading media.');
    }

    final local = file['local'];

    if (local is Map && local['is_downloading_completed'] == true) {
      final existingPath = local['path'];

      if (existingPath is String && existingPath.isNotEmpty) {
        final existingFile = io.File(existingPath);

        if (await existingFile.exists()) {
          return existingPath;
        }
      }
    }

    final fileId = (file['id'] as num?)?.toInt();

    if (fileId == null || fileId <= 0) {
      throw StateError('Telegram $mediaName file ID is invalid.');
    }

    final extra = 'voicemate_${mediaName}_download_'
        '${message.chatId}_${message.id}_'
        '${DateTime.now().microsecondsSinceEpoch}';

    final completer = Completer<String>();
    _pendingFileDownloads[extra] = completer;

    try {
      _setStatus('Downloading Telegram $mediaName...');

      TdPlugin.instance.tdSend(
        _clientId!,
        jsonEncode({
          '@type': 'downloadFile',
          'file_id': fileId,
          'priority': 16,
          'offset': 0,
          'limit': 0,
          'synchronous': true,
          '@extra': extra,
        }),
      );

      final path = await completer.future.timeout(
        const Duration(seconds: 90),
        onTimeout: () {
          _pendingFileDownloads.remove(extra);
          throw TimeoutException(
            'Telegram $mediaName download took too long.',
          );
        },
      );

      final downloadedFile = io.File(path);

      if (!await downloadedFile.exists()) {
        throw StateError(
          'Telegram $mediaName was downloaded but its file is missing.',
        );
      }

      _setStatus('Telegram $mediaName downloaded.');
      return path;
    } catch (error) {
      _pendingFileDownloads.remove(extra);
      debugPrint('VOICEMATE: $mediaName download failed: $error');
      rethrow;
    }
  }

  /// Downloads a received Telegram voice note and returns its local file path.
  ///
  /// The returned path can be passed to audioplayers:
  ///
  /// AudioPlayer().play(DeviceFileSource(path));
  ///
  /// This method does not play the audio itself.
  Future<String> downloadVoiceMessage(TelegramMessage message) async {
    if (message.contentType != 'messageVoiceNote') {
      throw ArgumentError(
        'The selected Telegram message is not a voice note.',
      );
    }

    if (_clientId == null || currentAuthStep != TdlibAuthStep.ready) {
      throw StateError(
        'Connect Telegram before downloading a voice message.',
      );
    }

    // Extract the voice file from:
    // message.content.voice_note.voice
    final content = message.rawData['content'];

    if (content is! Map) {
      throw StateError('Voice-message content is missing.');
    }

    final voiceNote = content['voice_note'];

    if (voiceNote is! Map) {
      throw StateError('Telegram voice-note information is missing.');
    }

    final voice = voiceNote['voice'];

    if (voice is! Map) {
      throw StateError('Telegram voice file information is missing.');
    }

    // Check whether TDLib has already downloaded this file.
    final local = voice['local'];

    if (local is Map) {
      final isCompleted = local['is_downloading_completed'] == true;

      final existingPath = local['path'];

      if (isCompleted && existingPath is String && existingPath.isNotEmpty) {
        final existingFile = io.File(existingPath);

        if (await existingFile.exists()) {
          debugPrint(
            'VOICEMATE: Voice message already downloaded: $existingPath',
          );

          return existingPath;
        }
      }
    }

    final fileId = (voice['id'] as num?)?.toInt();

    if (fileId == null || fileId <= 0) {
      throw StateError('Telegram voice file ID is invalid.');
    }

    final extra = 'voicemate_voice_download_${message.chatId}_'
        '${message.id}_${DateTime.now().microsecondsSinceEpoch}';

    final completer = Completer<String>();

    _pendingFileDownloads[extra] = completer;

    final request = <String, dynamic>{
      '@type': 'downloadFile',
      'file_id': fileId,
      'priority': 16,
      'offset': 0,
      'limit': 0,
      'synchronous': true,
      '@extra': extra,
    };

    try {
      _setStatus('Downloading Telegram voice message...');

      debugPrint(
        'VOICEMATE: Downloading voice file $fileId '
        'for message ${message.id}.',
      );

      TdPlugin.instance.tdSend(
        _clientId!,
        jsonEncode(request),
      );

      final downloadedPath = await completer.future.timeout(
        const Duration(seconds: 90),
        onTimeout: () {
          _pendingFileDownloads.remove(extra);

          throw TimeoutException(
            'Downloading the Telegram voice message took too long.',
          );
        },
      );

      final downloadedFile = io.File(downloadedPath);

      if (!await downloadedFile.exists()) {
        throw StateError(
          'Telegram reported a downloaded file, but it was not found.',
        );
      }

      _setStatus('Telegram voice message downloaded.');

      debugPrint(
        'VOICEMATE: Voice message downloaded to $downloadedPath',
      );

      return downloadedPath;
    } catch (error) {
      _pendingFileDownloads.remove(extra);

      debugPrint(
        'VOICEMATE: Voice download failed: $error',
      );

      rethrow;
    }
  }

  /// Completes the matching download request when TDLib returns a File.
  void _handleDownloadedFileResponse(
    Map<String, dynamic> json,
  ) {
    final extra = json['@extra'];

    if (extra is! String) return;

    final completer = _pendingFileDownloads.remove(extra);

    if (completer == null || completer.isCompleted) return;

    try {
      final local = json['local'];

      if (local is! Map) {
        throw StateError(
          'Telegram did not return local file information.',
        );
      }

      final path = local['path'];
      final completed = local['is_downloading_completed'] == true;

      if (path is! String || path.isEmpty) {
        throw StateError(
          'Telegram did not return local file information.',
        );
      }

      if (!completed) {
        throw StateError(
          'Telegram file download is not complete.',
        );
      }

      completer.complete(path);
    } catch (error) {
      completer.completeError(error);
    }
  }

  /// Marks the supplied messages as read after VoiceMate has finished
  /// reading them aloud. Only the selected message IDs are marked as viewed.
  void markMessagesAsRead({
    required int chatId,
    required List<int> messageIds,
  }) {
    if (_clientId == null || currentAuthStep != TdlibAuthStep.ready) return;

    final ids = messageIds.where((id) => id > 0).toSet().toList();

    if (ids.isEmpty) return;

    TdPlugin.instance.tdSend(
      _clientId!,
      jsonEncode({
        '@type': 'viewMessages',
        'chat_id': chatId,
        'message_ids': ids,
        'source': null,
        'force_read': true,
      }),
    );

    // Update the local unread badge immediately; TDLib will later publish the
    // authoritative updateChatReadInbox value from Telegram.
    final existing = _chatCache[chatId];

    if (existing != null) {
      final updatedUnread = max(0, existing.unreadCount - ids.length);

      final updatedRaw = Map<String, dynamic>.from(existing.rawData)
        ..['unread_count'] = updatedUnread;

      _chatCache[chatId] = existing.copyWith(
        unreadCount: updatedUnread,
        rawData: updatedRaw,
      );

      _publishChats();
    }
  }

  /// Fetches incoming messages that are still unread in Telegram.
  ///
  /// This does not call viewMessages/readChatInbox, so it does not
  /// intentionally mark messages as read before the user opens them.
  Future<List<TelegramMessage>> getUnreadMessages({
    int limitPerChat = 100,
  }) async {
    if (_clientId == null || currentAuthStep != TdlibAuthStep.ready) {
      throw StateError('Connect Telegram before reading unread messages.');
    }

    final unreadChats =
        _orderedChats().where((chat) => chat.unreadCount > 0).toList();

    if (unreadChats.isEmpty) return <TelegramMessage>[];

    final requests = <Future<List<TelegramMessage>>>[];

    for (final chat in unreadChats) {
      final extra =
          'voicemate_unread_${chat.id}_${DateTime.now().microsecondsSinceEpoch}';

      final completer = Completer<List<TelegramMessage>>();

      _pendingHistoryRequests[extra] = chat.id;
      _pendingUnreadRequests[extra] = completer;

      TdPlugin.instance.tdSend(
        _clientId!,
        jsonEncode({
          '@type': 'getChatHistory',
          'chat_id': chat.id,
          'from_message_id': 0,
          'offset': 0,
          'limit': limitPerChat.clamp(1, 100),
          'only_local': false,
          '@extra': extra,
        }),
      );

      requests.add(
        completer.future.timeout(
          const Duration(seconds: 20),
          onTimeout: () {
            _pendingUnreadRequests.remove(extra);
            _pendingHistoryRequests.remove(extra);

            return <TelegramMessage>[];
          },
        ),
      );
    }

    final batches = await Future.wait(requests);

    final messages = batches.expand((batch) => batch).toList()
      ..sort((a, b) {
        final byDate = a.date.compareTo(b.date);
        return byDate != 0 ? byDate : a.id.compareTo(b.id);
      });

    await _resolveUnreadSenderNames(messages);

    return messages;
  }

  Future<void> _resolveUnreadSenderNames(
    List<TelegramMessage> messages,
  ) async {
    final userIds = <int>{};

    for (final message in messages) {
      final sender = message.rawData['sender_id'];

      if (sender is Map && sender['@type'] == 'messageSenderUser') {
        final id = (sender['user_id'] as num?)?.toInt();

        if (id != null && !_userNames.containsKey(id)) {
          userIds.add(id);
        }
      }
    }

    final waits = <Future<void>>[];

    for (final userId in userIds) {
      final extra =
          'voicemate_user_${userId}_${DateTime.now().microsecondsSinceEpoch}';

      final completer = Completer<void>();

      _pendingUserRequests[extra] = userId;
      _userNameWaiters[userId] = completer;

      TdPlugin.instance.tdSend(
        _clientId!,
        jsonEncode({
          '@type': 'getUser',
          'user_id': userId,
          '@extra': extra,
        }),
      );

      waits.add(
        completer.future.timeout(
          const Duration(seconds: 5),
          onTimeout: () {
            _userNameWaiters.remove(userId);
          },
        ),
      );
    }

    if (waits.isNotEmpty) {
      await Future.wait(waits);
    }

    for (var i = 0; i < messages.length; i++) {
      final message = messages[i];
      final sender = message.rawData['sender_id'];

      String name = message.senderName;

      if (sender is Map && sender['@type'] == 'messageSenderUser') {
        final id = (sender['user_id'] as num?)?.toInt();

        if (id != null) {
          name = _userNames[id] ?? name;
        }
      } else if (sender is Map && sender['@type'] == 'messageSenderChat') {
        final id = (sender['chat_id'] as num?)?.toInt();

        if (id != null) {
          name = _chatCache[id]?.title ?? name;
        }
      }

      if (name.isEmpty) {
        name = _chatCache[message.chatId]?.title ?? 'Unknown sender';
      }

      messages[i] = message.copyWith(senderName: name);
    }
  }

  void _handleUserResponse(Map<String, dynamic> json) {
    final extra = json['@extra'];

    if (extra is! String) return;

    final userId = _pendingUserRequests.remove(extra);

    if (userId == null) return;

    _storeUserName(userId, json);
  }

  void _handleUserUpdate(Map<String, dynamic> json) {
    final user = json['user'];

    if (user is! Map<String, dynamic>) return;

    final userId = (user['id'] as num?)?.toInt();

    if (userId != null) {
      _storeUserName(userId, user);
    }
  }

  void _storeUserName(int userId, Map<String, dynamic> user) {
    final first = (user['first_name'] as String? ?? '').trim();
    final last = (user['last_name'] as String? ?? '').trim();

    final name = '$first $last'.trim();

    if (name.isNotEmpty) {
      _userNames[userId] = name;
    }

    final waiter = _userNameWaiters.remove(userId);

    if (waiter != null && !waiter.isCompleted) {
      waiter.complete();
    }
  }

  void _handleNewMessage(Map<String, dynamic> json) {
    final rawMessage = json['message'];

    if (rawMessage is! Map<String, dynamic>) return;

    final message = TelegramMessage.fromMap(rawMessage);

    if (message.chatId == 0) return;

    final messages = _messagesByChat[message.chatId];

    if (messages == null) return;

    if (messages.any((item) => item.id == message.id)) return;

    messages.add(message);
    messages.sort((a, b) => a.date.compareTo(b.date));

    _publishMessages(message.chatId);
  }

  void _publishMessages(int chatId) {
    if (!_messagesController.isClosed) {
      _messagesController.add(
        List<TelegramMessage>.unmodifiable(
          _messagesByChat[chatId] ?? const [],
        ),
      );
    }
  }

  /// Returns the saved Telegram contacts for the current account.
  Future<List<TelegramContact>> getContacts() async {
    if (_clientId == null || currentAuthStep != TdlibAuthStep.ready) {
      throw StateError('Connect Telegram before loading contacts.');
    }

    final extra = 'voicemate_contacts_${DateTime.now().microsecondsSinceEpoch}';

    final completer = Completer<List<int>>();
    _pendingContactListRequests[extra] = completer;

    TdPlugin.instance.tdSend(
      _clientId!,
      jsonEncode({
        '@type': 'getContacts',
        '@extra': extra,
      }),
    );

    final userIds = await completer.future.timeout(
      const Duration(seconds: 20),
    );

    // Retrieve names for contacts that are not already cached.
    final waits = <Future<void>>[];

    for (final userId in userIds) {
      if (_userNames.containsKey(userId)) continue;

      final existingWaiter = _userNameWaiters[userId];
      if (existingWaiter != null) {
        waits.add(existingWaiter.future);
        continue;
      }

      final userExtra =
          'voicemate_contact_user_${userId}_${DateTime.now().microsecondsSinceEpoch}';

      final userCompleter = Completer<void>();

      _pendingUserRequests[userExtra] = userId;
      _userNameWaiters[userId] = userCompleter;

      TdPlugin.instance.tdSend(
        _clientId!,
        jsonEncode({
          '@type': 'getUser',
          'user_id': userId,
          '@extra': userExtra,
        }),
      );

      waits.add(
        userCompleter.future.timeout(
          const Duration(seconds: 8),
          onTimeout: () {
            _userNameWaiters.remove(userId);
          },
        ),
      );
    }

    if (waits.isNotEmpty) {
      await Future.wait(waits);
    }

    return userIds.map((userId) {
      return TelegramContact(
        id: userId,
        name: _userNames[userId] ?? 'Unknown contact',
      );
    }).toList();
  }

  /// Imports a contact into Telegram using their phone number.
  Future<void> addContact({
    required String firstName,
    String lastName = '',
    required String phoneNumber,
  }) async {
    if (_clientId == null || currentAuthStep != TdlibAuthStep.ready) {
      throw StateError('Connect Telegram before adding contacts.');
    }

    final cleanFirstName = firstName.trim();
    final cleanLastName = lastName.trim();
    final cleanPhone = phoneNumber.replaceAll(
      RegExp(r'[\s()-]'),
      '',
    );

    if (cleanFirstName.isEmpty) {
      throw ArgumentError('Contact first name cannot be empty.');
    }

    if (!RegExp(r'^\+[1-9]\d{7,14}$').hasMatch(cleanPhone)) {
      throw ArgumentError(
        'Enter the phone number with country code, for example +2519XXXXXXXX.',
      );
    }

    final extra =
        'voicemate_import_contact_${DateTime.now().microsecondsSinceEpoch}';

    final completer = Completer<List<int>>();
    _pendingAddContactRequests[extra] = completer;

    try {
      TdPlugin.instance.tdSend(
        _clientId!,
        jsonEncode({
          '@type': 'importContacts',
          'contacts': [
            {
              '@type': 'contact',
              'phone_number': cleanPhone,
              'first_name': cleanFirstName,
              'last_name': cleanLastName,
              'vcard': '',
              'user_id': 0,
            },
          ],
          '@extra': extra,
        }),
      );

      final userIds = await completer.future.timeout(
        const Duration(seconds: 30),
      );

      if (userIds.isEmpty || userIds.first == 0) {
        throw StateError(
          'Telegram could not match this phone number to an account. '
          'Check the number and ask the person to make sure their Telegram '
          'account can be found by phone number.',
        );
      }

      _setStatus('Telegram contact added successfully.');
    } finally {
      _pendingAddContactRequests.remove(extra);
    }
  }

  /// Requests the main Telegram chat list.
  ///
  /// Chat objects arrive through updateNewChat updates.
  Future<void> refreshChats() async {
    if (_clientId == null || currentAuthStep != TdlibAuthStep.ready) {
      _setStatus('Connect Telegram before loading conversations.');
      return;
    }

    _setStatus('Loading your Telegram conversations...');

    final existing = _chatListLoadCompleter;

    if (existing != null && !existing.isCompleted) {
      await existing.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () {},
      );

      if (!existing.isCompleted &&
          identical(_chatListLoadCompleter, existing)) {
        _chatListLoadCompleter = null;
      }

      return;
    }

    final completer = Completer<void>();

    _chatListLoadCompleter = completer;

    final request = {
      '@type': 'getChats',
      'chat_list': {
        '@type': 'chatListMain',
      },
      'limit': 100,
      '@extra': _getChatsExtra,
    };

    TdPlugin.instance.tdSend(
      _clientId!,
      jsonEncode(request),
    );

    await completer.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () {},
    );

    if (!completer.isCompleted &&
        identical(_chatListLoadCompleter, completer)) {
      _chatListLoadCompleter = null;
    }
  }

  void _handleInitialChatsResponse(
    Map<String, dynamic> json,
  ) {
    final ids = json['chat_ids'];

    if (ids is List) {
      _chatOrder = ids.whereType<num>().map((id) => id.toInt()).toList();
    }

    _publishChats();

    final completer = _chatListLoadCompleter;

    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }

    _setStatus(
      'Telegram conversations loaded: ${_chatCache.length}',
    );

    debugPrint(
      'VOICEMATE: Received ${_chatOrder.length} chat IDs.',
    );
  }

  void _handleChatUpdate(
    Map<String, dynamic> json,
  ) {
    final type = json['@type'];

    if (type == 'updateNewChat') {
      final chat = json['chat'];

      if (chat is Map<String, dynamic>) {
        final model = TelegramChat.fromMap(chat);

        _chatCache[model.id] = model;

        if (!_chatOrder.contains(model.id)) {
          _chatOrder.insert(0, model.id);
        }

        _publishChats();
      }
    } else if (type == 'updateChatTitle') {
      final id = (json['chat_id'] as num?)?.toInt();
      final title = json['title'] as String?;

      if (id != null && title != null) {
        final existing = _chatCache[id];

        if (existing != null) {
          _chatCache[id] = existing.copyWith(
            title: title,
          );

          _publishChats();
        }
      }
    } else if (type == 'updateChatLastMessage') {
      final id = (json['chat_id'] as num?)?.toInt();
      final message = json['last_message'];

      if (id != null) {
        final existing = _chatCache[id];

        if (existing != null) {
          final updatedRaw = Map<String, dynamic>.from(
            existing.rawData,
          );

          updatedRaw['last_message'] = message;

          _chatCache[id] = existing.copyWith(
            lastMessageText: TelegramChat._extractMessageText(message),
            rawData: updatedRaw,
          );

          _publishChats();
        }

        final positions = json['positions'];

        if (positions is List && positions.isNotEmpty) {
          if (!_chatOrder.contains(id)) {
            _chatOrder.insert(0, id);
          }
        }
      }
    } else if (type == 'updateChatReadInbox') {
      final id = (json['chat_id'] as num?)?.toInt();

      if (id != null) {
        final existing = _chatCache[id];

        if (existing != null) {
          final updatedRaw = Map<String, dynamic>.from(
            existing.rawData,
          );

          final lastReadId = json['last_read_inbox_message_id'];
          final unreadCount = json['unread_count'];

          if (lastReadId != null) {
            updatedRaw['last_read_inbox_message_id'] = lastReadId;
          }

          if (unreadCount != null) {
            updatedRaw['unread_count'] = unreadCount;
          }

          _chatCache[id] = existing.copyWith(
            unreadCount: (unreadCount as num?)?.toInt() ?? existing.unreadCount,
            rawData: updatedRaw,
          );

          _publishChats();
        }
      }
    } else if (type == 'updateChatPosition') {
      final id = (json['chat_id'] as num?)?.toInt();

      if (id != null) {
        final positions = json['positions'];

        if (positions is List) {
          if (positions.isEmpty) {
            _chatOrder.remove(id);
            _chatCache.remove(id);
          } else {
            if (!_chatOrder.contains(id)) {
              _chatOrder.insert(0, id);
            }
          }
        }

        _publishChats();
      }
    }
  }

  List<TelegramChat> _orderedChats() {
    final result = <TelegramChat>[];

    for (final id in _chatOrder) {
      final chat = _chatCache[id];

      if (chat != null) {
        result.add(chat);
      }
    }

    // Include any cached chats not yet in the order list.
    for (final entry in _chatCache.entries) {
      if (!_chatOrder.contains(entry.key)) {
        result.add(entry.value);
      }
    }

    return result;
  }

  void _publishChats() {
    if (!_chatsController.isClosed) {
      _chatsController.add(
        List<TelegramChat>.unmodifiable(_orderedChats()),
      );
    }
  }

  void submitPhoneNumber(String phoneNumber) {
    final value = phoneNumber.trim();

    if (value.isEmpty) {
      throw ArgumentError('Phone number cannot be empty.');
    }

    TdPlugin.instance.tdSend(
      _clientId!,
      SetAuthenticationPhoneNumber(
        phoneNumber: value,
      ).toString(),
    );

    _setStatus('Submitting phone number...');
  }

  void submitCode(String code) {
    final value = code.trim();

    if (value.isEmpty) {
      throw ArgumentError('Verification code cannot be empty.');
    }

    TdPlugin.instance.tdSend(
      _clientId!,
      CheckAuthenticationCode(
        code: value,
      ).toString(),
    );

    _setStatus('Checking Telegram verification code...');
  }

  void submitPassword(String password) {
    if (password.trim().isEmpty) {
      throw ArgumentError('Password cannot be empty.');
    }

    TdPlugin.instance.tdSend(
      _clientId!,
      CheckAuthenticationPassword(
        password: password,
      ).toString(),
    );

    _setStatus('Checking two-step verification password...');
  }

  Future<void> leaveGroupOrChannel(TelegramChat chat) async {
    if (!_started || _clientId == null) {
      throw StateError('Telegram is not connected.');
    }

    final rawType = chat.rawData['type'];
    final type = rawType is Map
        ? Map<String, dynamic>.from(rawType)
        : <String, dynamic>{};

    final typeName = type['@type'];

    final isGroup = typeName == 'chatTypeBasicGroup' ||
        (typeName == 'chatTypeSupergroup' && type['is_channel'] != true);

    final isChannel =
        typeName == 'chatTypeSupergroup' && type['is_channel'] == true;

    if (!isGroup && !isChannel) {
      throw StateError(
        'This conversation is not a group or channel.',
      );
    }

    final extra =
        'voicemate_leave_${chat.id}_${DateTime.now().microsecondsSinceEpoch}';

    final completer = Completer<void>();
    _pendingLeaveRequests[extra] = completer;

    TdPlugin.instance.tdSend(
      _clientId!,
      jsonEncode({
        '@type': 'leaveChat',
        'chat_id': chat.id,
        '@extra': extra,
      }),
    );

    try {
      await completer.future.timeout(
        const Duration(seconds: 20),
        onTimeout: () {
          _pendingLeaveRequests.remove(extra);
          throw TimeoutException(
            'Telegram did not confirm leaving this group or channel.',
          );
        },
      );
    } catch (_) {
      _pendingLeaveRequests.remove(extra);
      rethrow;
    }

    // Remove the successfully left group or channel from the local chat list.
    _chatOrder.remove(chat.id);
    _chatCache.remove(chat.id);
    _publishChats();
  }

  void dispose() {
    _receiveTimer?.cancel();
    _receiveTimer = null;

    // Complete pending requests before closing the service streams.
    for (final completer in _pendingUnreadRequests.values) {
      if (!completer.isCompleted) {
        completer.complete(<TelegramMessage>[]);
      }
    }

    for (final completer in _userNameWaiters.values) {
      if (!completer.isCompleted) {
        completer.complete();
      }
    }

    for (final completer in _pendingSendRequests.values) {
      if (!completer.isCompleted) {
        completer.completeError(
          StateError('Telegram service was closed.'),
        );
      }
    }

    for (final completer in _pendingLeaveRequests.values) {
      if (!completer.isCompleted) {
        completer.completeError(
          StateError('Telegram service was closed.'),
        );
      }
    }

    // NEW: Stop waiting for any pending voice-file downloads.
    for (final completer in _pendingFileDownloads.values) {
      if (!completer.isCompleted) {
        completer.completeError(
          StateError('Telegram service was closed during file download.'),
        );
      }
    }

    _pendingUnreadRequests.clear();
    _pendingUserRequests.clear();
    _userNameWaiters.clear();
    _pendingSendRequests.clear();
    _pendingLeaveRequests.clear();
    _pendingFileDownloads.clear();
    _pendingHistoryRequests.clear();
    _pendingHistoryLimits.clear();
    _historyLoadingChats.clear();

    _statusController.close();
    _authStepController.close();
    _chatsController.close();
    _messagesController.close();

    _started = false;
  }
}
