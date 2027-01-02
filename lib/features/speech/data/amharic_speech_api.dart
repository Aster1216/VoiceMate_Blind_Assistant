import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

class AmharicSpeechApi {
  static const String _baseUrl = String.fromEnvironment(
    'AMHARIC_API_URL',
    defaultValue: 'http://10.188.106.110:8000',
  );

  final AudioRecorder _recorder = AudioRecorder();

  String? _recordingPath;

  Future<void> startRecording() async {
    print('VOICEMATE: Checking microphone permission...');

    final hasPermission = await _recorder.hasPermission();

    if (!hasPermission) {
      throw Exception('Microphone permission was denied.');
    }

    final directory = await getTemporaryDirectory();

    _recordingPath = '${directory.path}/voicemate_amharic.wav';

    const config = RecordConfig(
      encoder: AudioEncoder.wav,
      sampleRate: 16000,
      numChannels: 1,
      autoGain: true,
      echoCancel: true,
      noiseSuppress: true,
    );

    await _recorder.start(
      config,
      path: _recordingPath!,
    );

    print('VOICEMATE: Amharic recording started.');
  }

  Future<String> stopAndTranscribe() async {
    print('VOICEMATE: Stopping recording...');

    final path = await _recorder.stop();

    if (path == null || path.isEmpty) {
      throw Exception('No audio recording was created.');
    }

    final audioFile = File(path);

    if (!await audioFile.exists()) {
      throw Exception('The recorded audio file was not found.');
    }

    try {
      final audioSize = await audioFile.length();

      print('VOICEMATE: Recording stopped.');
      print('VOICEMATE: Audio path: $path');
      print('VOICEMATE: Audio size: $audioSize bytes');
      print('VOICEMATE: Server: $_baseUrl/transcribe');

      final request = http.MultipartRequest(
        'POST',
        Uri.parse('$_baseUrl/transcribe'),
      );
      request.headers['ngrok-skip-browser-warning'] = 'true';

      request.files.add(
        await http.MultipartFile.fromPath(
          'audio',
          path,
          filename: 'voicemate_amharic.wav',
        ),
      );

      print('VOICEMATE: Sending audio to backend...');

      final streamedResponse = await request.send().timeout(
        const Duration(minutes: 5),
        onTimeout: () {
          throw Exception(
            'Upload or backend response timed out after 5 minutes.',
          );
        },
      );

      print('VOICEMATE: Backend response headers received.');
      print('VOICEMATE: HTTP status: ${streamedResponse.statusCode}');

      final response = await http.Response.fromStream(
        streamedResponse,
      ).timeout(
        const Duration(minutes: 5),
        onTimeout: () {
          throw Exception(
            'Timed out while receiving the transcription response.',
          );
        },
      );

      print('VOICEMATE: Response body: ${response.body}');

      if (response.statusCode != 200) {
        throw Exception(
          'Speech server error (${response.statusCode}): '
          '${response.body}',
        );
      }

      final data = jsonDecode(response.body) as Map<String, dynamic>;

      final text = (data['text'] ?? '').toString().trim();

      if (text.isEmpty) {
        throw Exception('No Amharic speech was recognized.');
      }

      print('VOICEMATE: Transcription successful: $text');

      return text;
    } catch (error) {
      print('VOICEMATE ERROR: $error');
      rethrow;
    } finally {
      if (await audioFile.exists()) {
        await audioFile.delete();
      }

      _recordingPath = null;
    }
  }

  Future<void> dispose() async {
    if (await _recorder.isRecording()) {
      await _recorder.cancel();
    }

    await _recorder.dispose();
  }
}
