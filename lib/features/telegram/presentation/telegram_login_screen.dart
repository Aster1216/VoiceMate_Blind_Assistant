import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/localization/app_language.dart';
import '../data/tdlib_service.dart';

class TelegramLoginScreen extends StatefulWidget {
  const TelegramLoginScreen({
    required this.language,
    required this.service,
    super.key,
  });

  final AppLanguage language;
  final TdlibService service;

  @override
  State<TelegramLoginScreen> createState() =>
      _TelegramLoginScreenState();
}

class _TelegramLoginScreenState
    extends State<TelegramLoginScreen> {
  final TextEditingController _inputController =
      TextEditingController();

  late TdlibAuthStep _authStep;
  late String _status;

  StreamSubscription<TdlibAuthStep>? _authSubscription;
  StreamSubscription<String>? _statusSubscription;

  bool _isSubmitting = false;

  bool get _am => widget.language == AppLanguage.amharic;

  @override
  void initState() {
    super.initState();

    _authStep = widget.service.currentAuthStep;
    _status = widget.service.currentStatus;

    _authSubscription =
        widget.service.authStepStream.listen((step) {
      if (!mounted) return;

      setState(() {
        _authStep = step;
        _isSubmitting = false;
        _inputController.clear();
      });
    });

    _statusSubscription =
        widget.service.statusStream.listen((status) {
      if (!mounted) return;

      setState(() {
        _status = status;
      });
    });

    _startTelegram();
  }

  Future<void> _startTelegram() async {
    try {
      await widget.service.start();
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _authStep = TdlibAuthStep.error;
        _status = error.toString();
      });
    }
  }

  String get _title {
    switch (_authStep) {
      case TdlibAuthStep.phoneNumber:
        return _am
            ? 'የስልክ ቁጥርዎን ያስገቡ'
            : 'Enter your phone number';

      case TdlibAuthStep.code:
        return _am
            ? 'የማረጋገጫ ኮድ ያስገቡ'
            : 'Enter verification code';

      case TdlibAuthStep.password:
        return _am
            ? 'የሁለት-ደረጃ ይለፍ ቃል'
            : 'Two-step verification password';

      case TdlibAuthStep.ready:
        return _am
            ? 'ቴሌግራም ተገናኝቷል!'
            : 'Telegram connected!';

      case TdlibAuthStep.emailAddress:
        return _am
            ? 'ኢሜይል ያስፈልጋል'
            : 'Email address required';

      case TdlibAuthStep.emailCode:
        return _am
            ? 'የኢሜይል ኮድ ያስፈልጋል'
            : 'Email code required';

      case TdlibAuthStep.registration:
        return _am
            ? 'ምዝገባ ያስፈልጋል'
            : 'Registration required';

      case TdlibAuthStep.otherDeviceConfirmation:
        return _am
            ? 'በሌላ መሣሪያ ያረጋግጡ'
            : 'Confirm on another device';

      case TdlibAuthStep.closed:
        return _am
            ? 'ግንኙነቱ ተዘግቷል'
            : 'Connection closed';

      case TdlibAuthStep.error:
        return _am
            ? 'የግንኙነት ስህተት'
            : 'Connection error';

      case TdlibAuthStep.initializing:
        return _am
            ? 'ቴሌግራምን በማዘጋጀት ላይ...'
            : 'Initializing Telegram...';
    }
  }

  String get _inputLabel {
    switch (_authStep) {
      case TdlibAuthStep.phoneNumber:
        return _am
            ? 'ስልክ ቁጥር (+251...)'
            : 'Phone number (+251...)';

      case TdlibAuthStep.code:
        return _am
            ? 'የማረጋገጫ ኮድ'
            : 'Verification code';

      case TdlibAuthStep.password:
        return _am
            ? 'የቴሌግራም ይለፍ ቃል'
            : 'Telegram password';

      default:
        return '';
    }
  }

  Future<void> _submit() async {
    if (_isSubmitting) return;

    final value = _inputController.text.trim();

    if (value.isEmpty) {
      setState(() {
        _status = _am
            ? 'እባክዎ መረጃ ያስገቡ።'
            : 'Please enter a value.';
      });
      return;
    }

    setState(() {
      _isSubmitting = true;
    });

    try {
      switch (_authStep) {
        case TdlibAuthStep.phoneNumber:
          widget.service.submitPhoneNumber(value);
          break;

        case TdlibAuthStep.code:
          widget.service.submitCode(value);
          break;

        case TdlibAuthStep.password:
          widget.service.submitPassword(value);
          break;

        default:
          break;
      }

      _inputController.clear();
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _isSubmitting = false;
        _status = error.toString();
      });
    }
  }

  bool get _needsInput =>
      _authStep == TdlibAuthStep.phoneNumber ||
      _authStep == TdlibAuthStep.code ||
      _authStep == TdlibAuthStep.password;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _am ? 'የቴሌግራም ግንኙነት' : 'Connect Telegram',
        ),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    _authStep == TdlibAuthStep.ready
                        ? Icons.check_circle
                        : Icons.send,
                    size: 76,
                    color: _authStep == TdlibAuthStep.ready
                        ? Colors.green
                        : Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(height: 24),
                  Text(
                    _title,
                    textAlign: TextAlign.center,
                    style: Theme.of(context)
                        .textTheme
                        .headlineSmall
                        ?.copyWith(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 16),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      _status,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                  ),
                  const SizedBox(height: 28),

                  if (_authStep == TdlibAuthStep.initializing)
                    const CircularProgressIndicator(),

                  if (_needsInput) ...[
                    TextField(
                      controller: _inputController,
                      autofocus: true,
                      obscureText:
                          _authStep == TdlibAuthStep.password,
                      keyboardType:
                          _authStep == TdlibAuthStep.phoneNumber
                              ? TextInputType.phone
                              : _authStep == TdlibAuthStep.code
                                  ? TextInputType.number
                                  : TextInputType.visiblePassword,
                      decoration: InputDecoration(
                        labelText: _inputLabel,
                        border: const OutlineInputBorder(),
                        prefixIcon: Icon(
                          _authStep == TdlibAuthStep.phoneNumber
                              ? Icons.phone
                              : _authStep == TdlibAuthStep.code
                                  ? Icons.pin
                                  : Icons.lock,
                        ),
                      ),
                      onSubmitted: (_) => _submit(),
                    ),
                    const SizedBox(height: 20),
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: FilledButton(
                        onPressed:
                            _isSubmitting ? null : _submit,
                        child: _isSubmitting
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Text(_am ? 'ቀጥል' : 'Continue'),
                      ),
                    ),
                  ],

                  if (_authStep == TdlibAuthStep.ready)
                    FilledButton.icon(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.check),
                      label: Text(_am ? 'ጨርስ' : 'Done'),
                    ),

                  if (_authStep ==
                      TdlibAuthStep.otherDeviceConfirmation)
                    Text(
                      _am
                          ? 'በቴሌግራም የተገናኘበትን ሌላ መሣሪያ ይክፈቱና ግንኙነቱን ያረጋግጡ።'
                          : 'Open Telegram on your other device and approve this login.',
                      textAlign: TextAlign.center,
                    ),

                  if (_authStep == TdlibAuthStep.emailAddress ||
                      _authStep == TdlibAuthStep.emailCode ||
                      _authStep == TdlibAuthStep.registration)
                    Text(
                      _am
                          ? 'ይህ የማረጋገጫ ዘዴ በአሁኑ ስሪት ገና አልተደገፈም።'
                          : 'This authentication method is not supported in the current version.',
                      textAlign: TextAlign.center,
                    ),

                  // No retry button here.
                  // If TDLib fails or closes, restart the app
                  // before attempting a fresh connection.
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    _statusSubscription?.cancel();
    _inputController.dispose();
    super.dispose();
  }
}