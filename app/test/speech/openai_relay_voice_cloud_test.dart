import 'dart:convert';
import 'dart:typed_data';

import 'package:workspace_pilot/speech/deepseek_speech.dart';
import 'package:workspace_pilot/speech/voice_cloud.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Uint8List _fakeWav() => Uint8List.fromList(List<int>.filled(44 + 320, 0));

void main() {
  test('OpenAiRelayAudioCloud posts input_audio WAV to /chat/completions and returns transcript', () async {
    late http.Request captured;
    final cloud = OpenAiRelayAudioCloud(
      baseUrl: 'https://relay.example.com',
      apiKey: 'test-key-not-real',
      client: () => MockClient((req) async {
        captured = req;
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': ' 你好，幫我查一下项目 '},
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );

    final text = await cloud.transcribe(_fakeWav());
    expect(text, '你好，幫我查一下项目');
    expect(captured.url.toString(), 'https://relay.example.com/v1/chat/completions');
    expect(captured.headers['authorization'], 'Bearer test-key-not-real');

    final body = jsonDecode(captured.body) as Map<String, Object?>;
    expect(body['model'], 'gpt-6.3-astra');
    final messages = body['messages']! as List<Object?>;
    final userMsg = messages[1]! as Map<String, Object?>;
    final content = userMsg['content']! as List<Object?>;
    final audioPart = content[1]! as Map<String, Object?>;
    expect(audioPart['type'], 'input_audio');
    final audioObj = audioPart['input_audio']! as Map<String, Object?>;
    expect(audioObj['format'], 'wav');
    expect(audioObj['data'], base64Encode(_fakeWav()));
  });

  test('OpenAiRelayAudioCloud falls back to /audio/transcriptions (whisper-1) on HTTP 404', () async {
    final paths = <String>[];
    final cloud = OpenAiRelayAudioCloud(
      baseUrl: 'https://api.example.com/v1',
      apiKey: 'test-key-not-real',
      client: () => MockClient((req) async {
        paths.add(req.url.path);
        if (req.url.path.endsWith('/chat/completions')) {
          return http.Response('{"error":{"message":"model not found"}}', 404);
        }
        return http.Response(jsonEncode({'text': 'fallback transcript'}), 200);
      }),
    );

    final text = await cloud.transcribe(_fakeWav());
    expect(text, 'fallback transcript');
    expect(paths, ['/v1/chat/completions', '/v1/audio/transcriptions']);
  });

  test('OpenAiRelayAudioCloud maps 401 and 429 to DeepSeekSpeechError', () async {
    for (final (code, expected) in [
      (401, DeepSeekSpeechFailure.unauthorized),
      (429, DeepSeekSpeechFailure.rateLimited),
      (503, DeepSeekSpeechFailure.busy),
    ]) {
      final cloud = OpenAiRelayAudioCloud(
        baseUrl: 'https://relay.example.com/v1',
        apiKey: 'test-key-not-real',
        client: () => MockClient((_) async => http.Response('error', code)),
      );
      await expectLater(
        () => cloud.transcribe(_fakeWav()),
        throwsA(isA<DeepSeekSpeechError>().having((e) => e.failure, 'failure', expected)),
      );
    }
  });

  test('OpenAiRelayAudioCloud rejects insecure remote HTTP base URL when key is present', () async {
    final cloud = OpenAiRelayAudioCloud(
      baseUrl: 'http://insecure.example.com/v1',
      apiKey: 'test-key-not-real',
      client: () => MockClient((_) async => throw StateError('should not send')),
    );
    await expectLater(
      () => cloud.transcribe(_fakeWav()),
      throwsA(isA<DeepSeekSpeechError>().having((e) => e.failure, 'failure', DeepSeekSpeechFailure.insecure)),
    );
  });
}
