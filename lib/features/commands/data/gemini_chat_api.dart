
import 'dart:convert';
import 'package:http/http.dart' as http;

class GeminiChatApi {
  const GeminiChatApi();

  static const String _baseUrl =
      String.fromEnvironment('AMHARIC_API_URL');

  bool get isConfigured => _baseUrl.trim().isNotEmpty;

  Future<String> sendMessage({
    required String text,
    required String language,
    List<Map<String, String>> history = const [],
  }) async {
    if (!isConfigured) {
      throw Exception('VoiceMate backend URL is not configured.');
    }

    final url = Uri.parse(
      '${_baseUrl.replaceFirst(RegExp(r'/+$'), '')}/chat',
    );

    final response = await http.post(
      url,
      headers: {
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'text': text,
        'language': language,
        'history': history,
      }),
    ).timeout(const Duration(seconds: 40));

    final data = jsonDecode(response.body);

    if (response.statusCode != 200) {
      throw Exception(
        data['detail'] ?? 'Gemini chat request failed.',
      );
    }

    final reply = data['reply'];

    if (reply == null || reply.toString().trim().isEmpty) {
      throw Exception('Gemini returned an empty response.');
    }

    return reply.toString();
  }
}

