
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

class LocalSpeechApi {
  LocalSpeechApi({this.baseUrl = 'http://172.26.239.110:8000'});

  final String baseUrl;
  final AudioRecorder _recorder = AudioRecorder();

  String? _recordingPath;

  Future<bool> hasPermission() {
    return _recorder.hasPermission();
  }

  Future<void> startRecording() async {
    final hasMicPermission = await hasPermission();

    if (!hasMicPermission) {
      throw Exception('Microphone permission was denied.');
    }

    final directory = await getTemporaryDirectory();
    _recordingPath =
        '${directory.path}${Platform.pathSeparator}voicemate_recording.wav';

    await _recorder.start(
      const RecordConfig(
        encoder: AudioEncoder.wav,
        sampleRate: 16000,
        numChannels: 1,
      ),
      path: _recordingPath!,
    );
  }

  Future<String> stopAndTranscribe() async {
    final path = await _recorder.stop();

    if (path == null || path.isEmpty) {
      throw Exception('No recording was created.');
    }

    final audioFile = File(path);

    if (!await audioFile.exists()) {
      throw Exception('Recording file was not found.');
    }

    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$baseUrl/transcribe'),
    );

    request.files.add(
      await http.MultipartFile.fromPath('audio', audioFile.path),
    );

    final streamedResponse = await request.send().timeout(
      const Duration(seconds: 120),
    );

    final response = await http.Response.fromStream(streamedResponse);
    final responseData =
        jsonDecode(response.body) as Map<String, dynamic>;

    if (response.statusCode != 200) {
      throw Exception(
        responseData['detail']?.toString() ??
            'Speech recognition failed.',
      );
    }

    return responseData['text']?.toString() ?? '';
  }

  Future<void> dispose() async {
    await _recorder.dispose();
  }
}
