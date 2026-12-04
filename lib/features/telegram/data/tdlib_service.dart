
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:handy_tdlib_next/handy_tdlib_next.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/foundation.dart';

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

class TdlibService {
  TdlibService();

  static const int _apiId =
      int.fromEnvironment('TELEGRAM_API_ID');

  static const String _apiHash =
      String.fromEnvironment('TELEGRAM_API_HASH');

  static const FlutterSecureStorage _secureStorage =
      FlutterSecureStorage();

  static const String _databaseKeyName =
      'voicemate_tdlib_database_key';

  final StreamController<String> _statusController =
      StreamController<String>.broadcast();

  final StreamController<TdlibAuthStep> _authStepController =
      StreamController<TdlibAuthStep>.broadcast();

  Stream<String> get statusStream => _statusController.stream;

  Stream<TdlibAuthStep> get authStepStream =>
      _authStepController.stream;

  String currentStatus = 'Not connected';

  TdlibAuthStep currentAuthStep = TdlibAuthStep.initializing;

  int? _clientId;
  Timer? _receiveTimer;
  bool _started = false;
  bool _parametersSent = false;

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

    // TdPlugin.initialize() is already called in main.dart.
    _clientId = TdPlugin.instance.tdCreateClientId();

    debugPrint('VOICEMATE TDLib: Login client ID = $_clientId');

    _started = true;

    // Explicitly request the current authorization state.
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

  void _receiveUpdate() {
    try {
      final raw = TdPlugin.instance.tdReceive(0.05);

      if (raw == null || raw.isEmpty) return;

      final Map<String, dynamic> json =
          jsonDecode(raw) as Map<String, dynamic>;

      if (json['@type'] == 'error') {
        _setAuthStep(TdlibAuthStep.error);
        _setStatus(
          'Telegram error: ${json['message'] ?? 'Unknown error'}',
        );
        return;
      }

      final object = convertMapToObject(json);

      if (object is UpdateAuthorizationState) {
        unawaited(
          _handleAuthorizationState(object.authorizationState),
        );
      }
    } catch (error) {
      _setAuthStep(TdlibAuthStep.error);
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
    } else if (state is AuthorizationStateClosing) {
      _setStatus('Closing Telegram connection...');
    } else if (state is AuthorizationStateLoggingOut) {
      _setStatus('Logging out of Telegram...');
    }
  }

  Future<void> _sendTdlibParameters() async {
    final appDirectory = await getApplicationSupportDirectory();

    final databaseDirectory =
        Directory('${appDirectory.path}/telegram_database');

    final filesDirectory =
        Directory('${appDirectory.path}/telegram_files');

    await databaseDirectory.create(recursive: true);
    await filesDirectory.create(recursive: true);

    String? databaseKey =
        await _secureStorage.read(key: _databaseKeyName);

    if (databaseKey == null) {
      final random = Random.secure();

      databaseKey = List<int>.generate(
        32,
        (_) => random.nextInt(256),
      ).map((byte) => byte.toRadixString(16).padLeft(2, '0'))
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

  void dispose() {
    _receiveTimer?.cancel();
    _receiveTimer = null;

    _statusController.close();
    _authStepController.close();

    _started = false;
  }
}
