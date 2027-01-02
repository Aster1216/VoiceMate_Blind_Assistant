import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../domain/voice_command.dart';

/// Structured response from the Gemini-backed `POST /parse-command` endpoint.
///
/// Either [command] contains a confident Telegram/VoiceMate action to run
/// through `CommandProcessor`, or [reply] contains a natural spoken response
/// (for casual speech, general questions, or clarification follow-ups).
class AiCommandResponse {
  const AiCommandResponse({
    this.command,
    this.reply,
    this.sourceLanguage = 'und',
  });

  final VoiceCommand? command;
  final String? reply;
  final String sourceLanguage;
}

/// Calls the VoiceMate FastAPI backend (`POST /parse-command`) to interpret
/// natural, unstructured Amharic, English, or mixed utterances when the fast
/// rule-based parser returns [VoiceIntent.unknown].
class AiCommandApi {
  const AiCommandApi({this.baseUrl = _defaultBaseUrl});

  static const String _defaultBaseUrl =
      String.fromEnvironment('AMHARIC_API_URL');

  static const double _minConfidence = 0.5;
  static const Duration _timeout = Duration(seconds: 15);

  final String baseUrl;

  bool get isConfigured => baseUrl.trim().isNotEmpty;

  /// Sends unstructured speech plus recent conversation history and contact
  /// titles to Gemini, returning either a validated [VoiceCommand] or a
  /// natural spoken [AiCommandResponse.reply] (or `null` if unavailable).
  Future<AiCommandResponse?> understand({
    required String text,
    required String language,
    List<String> contacts = const <String>[],
    List<Map<String, String>> history = const <Map<String, String>>[],
  }) async {
    final trimmedUrl = baseUrl.trim();
    final utterance = text.trim();
    if (trimmedUrl.isEmpty || utterance.isEmpty) {
      return null;
    }

    final cleanUrl = trimmedUrl.endsWith('/')
        ? trimmedUrl.substring(0, trimmedUrl.length - 1)
        : trimmedUrl;

    final cleanContacts = contacts
        .map((name) => name.trim())
        .where((name) => name.isNotEmpty)
        .take(150)
        .toList();

    final cleanHistory = history
        .where((turn) {
          final role = turn['role'];
          final turnText = turn['text']?.trim() ?? '';
          return (role == 'user' || role == 'assistant') && turnText.isNotEmpty;
        })
        .take(6)
        .toList();

    try {
      final response = await http
          .post(
            Uri.parse('$cleanUrl/parse-command'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'text': utterance,
              'language': language,
              'contacts': cleanContacts,
              'history': cleanHistory,
            }),
          )
          .timeout(_timeout);

      if (response.statusCode != 200) {
        debugPrint(
          'VOICEMATE AI parse HTTP ${response.statusCode}: ${response.body}',
        );
        return null;
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        return null;
      }

      final sourceLanguage =
          (decoded['sourceLanguage']?.toString() ?? 'und').trim().toLowerCase();
      final normalizedLanguage =
          (sourceLanguage == 'am' || sourceLanguage == 'en')
              ? sourceLanguage
              : 'und';

      String? cleanOptional(dynamic value) {
        if (value == null) return null;
        final s = value.toString().trim();
        return s.isEmpty ? null : s;
      }

      final intent = _parseIntent(decoded['intent']?.toString());
      final confidence = (decoded['confidence'] as num?)?.toDouble() ?? 0.0;
      final reply = cleanOptional(decoded['reply']);

      VoiceCommand? command;
      if (intent != VoiceIntent.unknown && confidence >= _minConfidence) {
        command = VoiceCommand(
          intent: intent,
          recipientName: cleanOptional(decoded['recipientName']),
          messageText: cleanOptional(decoded['messageText']),
          sourceLanguage: normalizedLanguage,
          confidence: confidence.clamp(0.0, 1.0),
        );
      }

      if (command == null && reply == null) {
        return null;
      }

      return AiCommandResponse(
        command: command,
        reply: reply,
        sourceLanguage: normalizedLanguage,
      );
    } catch (error) {
      debugPrint('VOICEMATE AI parse fallback error: $error');
      return null;
    }
  }

  /// Convenience wrapper returning only the parsed [VoiceCommand], if any.
  Future<VoiceCommand?> parseCommand({
    required String text,
    required String language,
    List<String> contacts = const <String>[],
  }) async {
    final result = await understand(
      text: text,
      language: language,
      contacts: contacts,
    );
    return result?.command;
  }

  static VoiceIntent _parseIntent(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return VoiceIntent.unknown;
    }
    final name = raw.trim();
    for (final intent in VoiceIntent.values) {
      if (intent.name == name) {
        return intent;
      }
    }
    return VoiceIntent.unknown;
  }
}
