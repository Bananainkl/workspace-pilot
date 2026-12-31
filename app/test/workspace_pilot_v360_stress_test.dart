import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:workspace_pilot/knowledge/kb_s2t.dart';
import 'package:workspace_pilot/projects/long_term_memory_service.dart';
import 'package:workspace_pilot/projects/project_workspace_service.dart';
import 'package:workspace_pilot/state/openai_relay_setup.dart';
import 'package:workspace_pilot/speech/voice_cloud.dart';
import 'package:workspace_pilot/ui/chat/empty_state.dart';
import 'package:workspace_pilot/ui/common/m3e_components.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'chat/support/harness.dart';

void main() {
  group('OpenAiRelayAudioCloud v3.6.0 hardening', () {
    test('sends reasoning_effort none and Workspace Pilot/3.6.0 user-agent', () async {
      late http.Request captured;
      final client = MockClient((req) async {
        captured = req;
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': '你好，請查詢示例项目條款。'},
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final cloud = OpenAiRelayAudioCloud(
        baseUrl: 'https://relay.example.com/v1',
        apiKey: 'sk-test-dummy',
        model: 'gpt-6.3-astra',
        client: () => client,
      );
      final text = await cloud.transcribe(Uint8List.fromList([1, 2, 3, 4]));
      expect(text, '你好，請查詢示例项目條款。');
      expect(captured.headers['user-agent'], 'Workspace Pilot/3.7.1');
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['reasoning_effort'], 'none');
    });

    test('falls back to whisper-1 on 400/404/415/422/501', () async {
      for (final status in [400, 404, 415, 422, 501]) {
        final hits = <String>[];
        final cloud = OpenAiRelayAudioCloud(
          baseUrl: 'https://relay.example.com/v1',
          apiKey: 'sk-test-dummy',
          model: 'gpt-6.3-astra',
          client: () => MockClient((req) async {
            hits.add(req.url.path);
            if (req.url.path.endsWith('/chat/completions')) {
              return http.Response('upstream error', status);
            }
            return http.Response(
              jsonEncode({'text': 'fallback ok'}),
              200,
              headers: {'content-type': 'application/json'},
            );
          }),
        );
        final out = await cloud.transcribe(Uint8List.fromList([1, 2, 3, 4]));
        expect(out, 'fallback ok', reason: 'status $status');
        expect(hits, ['/v1/chat/completions', '/v1/audio/transcriptions']);
      }
    });

    test('retries without reasoning_effort when relay rejects reasoning param', () async {
      final efforts = <Object?>[];
      final cloud = OpenAiRelayAudioCloud(
        baseUrl: 'https://relay.example.com/v1',
        apiKey: 'sk-test-dummy',
        model: 'gpt-6.3-astra',
        client: () => MockClient((req) async {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          efforts.add(body['reasoning_effort']);
          if (efforts.length == 1) {
            return http.Response('unknown parameter: reasoning_effort', 400);
          }
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': 'retry ok'},
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      expect(await cloud.transcribe(Uint8List.fromList([1, 2, 3, 4])), 'retry ok');
      expect(efforts, ['none', null]);
    });

    test('filters silent-audio refusals without dropping real speech', () async {
      expect(OpenAiRelayAudioCloud.isAudioRefusalText("I'm sorry, there is no audible speech."), isTrue);
      expect(OpenAiRelayAudioCloud.isAudioRefusalText("I'm sorry, I can't transcribe this."), isTrue);
      expect(OpenAiRelayAudioCloud.isAudioRefusalText("I'm sorry, I'll be late to the meeting."), isFalse);
      expect(OpenAiRelayAudioCloud.isAudioRefusalText('抱歉，我無法轉錄這段音頻。'), isTrue);
      expect(OpenAiRelayAudioCloud.isAudioRefusalText('無法辨識'), isTrue);
      expect(OpenAiRelayAudioCloud.isAudioRefusalText('无法识别'), isTrue);
      expect(
        OpenAiRelayAudioCloud.isAudioRefusalText(
          'Sorry about the delay yesterday. Let me read the full paragraph carefully: '
          '${'word ' * 40}',
        ),
        isFalse,
      );
    });
  });

  group('LongTermMemoryService & ProjectWorkspaceService stress', () {
    test('redacts expanded secret patterns and keeps top headers across >12KB overflow', () {
      const secrets = 'sk-1234567890abcdefghijklmn '
          'ghp_1234567890abcdefghijklmnopqrstuvwx '
          'github_pat_1234567890abcdefghijklmnopqrstuvwx '
          'AIzaSyDummyKey1234567890abcdefgh '
          'AKIAIOSFODNN7EXAMPLE '
          'xoxb-123456789012-1234567890123-abcdef '
          'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0';
      final cleaned = LongTermMemoryService.redactSecrets(secrets);
      for (final leak in ['sk-1234', 'ghp_1234', 'github_pat_', 'AIzaSy', 'AKIAIOS', 'xoxb-', 'eyJhbGci']) {
        expect(cleaned.contains(leak), isFalse, reason: 'leaked $leak');
      }

      final buf = StringBuffer(LongTermMemoryService.defaultTemplate);
      for (var i = 0; i < 60; i++) {
        buf.writeln('\n### 复盘快照 (2026-12-${((i % 28) + 1).toString().padLeft(2, '0')} 10:00)');
        buf.writeln('- 快照 #$i ${'關鍵數字摘要'.padRight(260, '甲')}');
      }
      final trimmed = LongTermMemoryService.trimLongTermMemory(buf.toString());
      expect(trimmed.length, lessThanOrEqualTo(8000));
      expect(trimmed.startsWith('# 用户长期记忆与工作偏好'), isTrue);
      expect(trimmed.contains('## 1. 输出与语言偏好'), isTrue);
      expect(trimmed.contains('## 2. 常用工作流与领域重点'), isTrue);
      expect(trimmed.contains('快照 #59'), isTrue);
      expect(trimmed.contains('快照 #0 '), isFalse);
    });

    test('createProject updates existing project.json and MEMORY.md on new explicit goal', () async {
      final root = Directory.systemTemp.createTempSync('workspace_pilot_proj_meta_');
      try {
        await ProjectWorkspaceService.shared.createProject(
          name: 'ClientA',
          goal: 'Goal One',
          overrideRoot: root,
        );
        await ProjectWorkspaceService.shared.createProject(
          name: 'ClientA',
          goal: 'Goal Two',
          overrideRoot: root,
        );
        final meta = jsonDecode(
          File('${root.path}/ClientA/.workspace-pilot/project.json').readAsStringSync(),
        ) as Map<String, dynamic>;
        expect(meta['goal'], 'Goal Two');
        expect(File('${root.path}/ClientA/MEMORY.md').readAsStringSync(), contains('Goal Two'));
      } finally {
        root.deleteSync(recursive: true);
      }
    });
  });

  group('kb_s2t bidirectional phrases', () {
    test('converts context-sensitive phrases accurately', () {
      expect(toTraditional('发展'), '發展');
      expect(toTraditional('升级'), '升級');
      expect(toTraditional('复杂'), '複雜');
      expect(toTraditional('公里'), '公里');
      expect(toSimplified('同行優惠'), '同行优惠');
      expect(toSimplified('展業銷售'), '展业销售');
      expect(toSimplified('發展'), '发展');
      expect(toSimplified('複雜'), '复杂');
    });
  });

  group('Android UI layout stress (360dp narrow phone)', () {
    testWidgets('M3ExpressiveButtonGroup renders Medium without ellipsis truncation', (tester) async {
      tester.view.physicalSize = const Size(360, 780) * 2;
      tester.view.devicePixelRatio = 2.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: M3ExpressiveButtonGroup<String>(
                selected: 'medium',
                onSelected: (_) {},
                items: const [
                  M3ExpressiveGroupItem(value: 'off', label: 'Off'),
                  M3ExpressiveGroupItem(value: 'low', label: 'Low'),
                  M3ExpressiveGroupItem(value: 'medium', label: 'Medium'),
                  M3ExpressiveGroupItem(value: 'high', label: 'High'),
                  M3ExpressiveGroupItem(value: 'max', label: 'Max'),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final mediumParagraph = tester.renderObject<RenderParagraph>(find.text('Medium'));
      expect(mediumParagraph.didExceedMaxLines, isFalse);
      expect(find.ancestor(of: find.text('Medium'), matching: find.byType(FittedBox)), findsOneWidget);
    });

    testWidgets('ChatEmptyState renders cleanly with 320dp soft keyboard inset', (tester) async {
      tester.view.physicalSize = const Size(360, 780) * 2;
      tester.view.devicePixelRatio = 2.0;
      tester.view.viewInsets = const FakeViewPadding(bottom: 320 * 2);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.view.resetViewInsets();
      });
      await tester.pumpWidget(
        testApp(
          Scaffold(
            body: SingleChildScrollView(
              child: ChatEmptyState(
                connected: true,
                onSuggestion: (_) {},
                workspace: 'Default workspace',
                onWorkspace: () {},
                tips: const [],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('v3.7.1 hardening regressions', () {
    test('normalizeOpenAiRelayUrl rejects invalid hosts and adds https scheme', () {
      expect(normalizeOpenAiRelayUrl('relay.example.com'), 'https://relay.example.com/v1');
      expect(normalizeOpenAiRelayUrl('https://example.com'), 'https://example.com/v1');
      expect(normalizeOpenAiRelayUrl('http://localhost:8080/v1/'), 'http://localhost:8080/v1');
      expect(normalizeOpenAiRelayUrl('ftp://example.com/v1'), '');
      expect(normalizeOpenAiRelayUrl('not a url'), '');
    });

    test('trimLongTermMemory preserves newest tail when headerless', () {
      final longText = '${'A' * 9000}NEWEST_TAIL_MARKER';
      final trimmed = LongTermMemoryService.trimLongTermMemory(longText, maxChars: 8000);
      expect(trimmed.length, lessThanOrEqualTo(8000));
      expect(trimmed.contains('NEWEST_TAIL_MARKER'), isTrue);
    });
  });
}
