import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/app_updater.dart';
import 'package:paper_base/data/openai_service.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/data/voice_recorder.dart';
import 'package:paper_base/model/ai_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  group('v0.6.0 Updater, Thinking Effort & Streaming Voice Input', () {
    test('compareSemver handles v-prefixes, build metadata, and patch bumps', () {
      expect(compareSemver('v0.6.0', '0.5.0'), greaterThan(0));
      expect(compareSemver('0.6.0+6', 'v0.6.0'), equals(0));
      expect(compareSemver('0.5.9', '0.6.0'), lessThan(0));
      expect(compareSemver('1.0.0', '0.9.9'), greaterThan(0));
      expect(formatByteSize(1536 * 1024), '1.5 MB');
    });

    test('AppSettings persists thinking levels, voice model, and cached models', () {
      const s = AppSettings(
        qaThinkingLevel: AiThinkingLevel.high,
        translateThinkingLevel: AiThinkingLevel.low,
        aiVoiceModel: 'whisper-1',
        aiCachedModels: ['gpt-5.4', 'o4-mini'],
      );
      final restored = AppSettings.fromJson(s.toJson());
      expect(restored.qaThinkingLevel, AiThinkingLevel.high);
      expect(restored.translateThinkingLevel, AiThinkingLevel.low);
      expect(restored.effectiveAiVoiceModel, 'whisper-1');
      expect(restored.aiCachedModels, ['gpt-5.4', 'o4-mini']);
    });

    test('buildPcm16MonoWav produces valid 44-byte RIFF WAVE header & RMS', () {
      final pcm = Uint8List(3200);
      final bd = ByteData.sublistView(pcm);
      for (var i = 0; i < 1600; i++) {
        bd.setInt16(i * 2, (i.isEven ? 6000 : -6000), Endian.little);
      }
      final wav = buildPcm16MonoWav(pcm, sampleRate: 16000);
      expect(wav.length, 44 + 3200);
      expect(ascii.decode(wav.sublist(0, 4)), 'RIFF');
      expect(ascii.decode(wav.sublist(8, 12)), 'WAVE');
      expect(ascii.decode(wav.sublist(36, 40)), 'data');
      final level = computePcm16NormalizedLevel(pcm);
      expect(level, greaterThan(0.5));
      expect(level, lessThanOrEqualTo(1.0));
    });

    test('OpenAiService negotiates xhigh thinking downgrade & audio transcription fallback', () async {
      final receivedEfforts = <String?>[];
      final receivedAudioModels = <String>[];

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        if (req.uri.path.endsWith('/chat/completions')) {
          final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
          final eff = body['reasoning_effort'] as String?;
          receivedEfforts.add(eff);
          if (eff == 'xhigh') {
            req.response
              ..statusCode = 400
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'error': {'message': 'Invalid reasoning_effort xhigh'}}));
            await req.response.close();
            return;
          }
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType(
              'text',
              'event-stream',
              charset: 'utf-8',
            )
            ..add(
              utf8.encode(
                'data: {"choices":[{"delta":{"content":"思考完成"}}]}\n\n'
                'data: [DONE]\n\n',
              ),
            );
          await req.response.close();
          return;
        }

        if (req.uri.path.endsWith('/audio/transcriptions')) {
          final rawBytes = await req.fold<List<int>>([], (a, b) => a..addAll(b));
          final rawText = latin1.decode(rawBytes);
          if (rawText.contains('gpt-4o-mini-transcribe')) {
            receivedAudioModels.add('gpt-4o-mini-transcribe');
            req.response
              ..statusCode = 404
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'error': {'message': 'model gpt-4o-mini-transcribe not found'}}));
            await req.response.close();
            return;
          }
          receivedAudioModels.add('whisper-1');
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'text': '石蜡液膜夹带与退移率关系'}));
          await req.response.close();
        }
      });

      final ep = OpenAiEndpoint(
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
        apiKey: 'sk-test-local',
        model: 'gpt-5.4',
        proxyMode: AiProxyMode.direct,
      );
      const svc = OpenAiService();

      final chatOut = await svc.streamChat(
        endpoint: ep,
        thinkingLevel: AiThinkingLevel.xhigh,
        messages: const [
          {'role': 'user', 'content': '测试'},
        ],
      ).join();
      expect(chatOut, '思考完成');
      expect(receivedEfforts, ['xhigh', 'high']);

      final wav = buildPcm16MonoWav(Uint8List(6400));
      final transcript = await svc.transcribeAudioWav(
        endpoint: ep,
        wavBytes: wav,
      );
      expect(transcript, '石蜡液膜夹带与退移率关系');
      expect(receivedAudioModels, ['gpt-4o-mini-transcribe', 'whisper-1']);
    });
  });
}
