import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:workspace_pilot_agent_core/workspace_pilot_agent_core.dart';
import 'package:workspace_pilot_hermes_client/workspace_pilot_hermes_client.dart';
import 'package:test/test.dart';

void main() {
  group('HermesGatewayClient end-to-end REST + WebSocket', () {
    late HttpServer server;
    late Uri baseUri;
    var memoryContent = '# MEMORY\n- Prefers Xiaomi Pad 8 Pro 3:2 workstation layout.';
    var rolledBackId = '';
    var approvedId = '';
    WebSocket? activeWs;

    setUp(() async {
      rolledBackId = '';
      approvedId = '';
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUri = Uri.parse('http://127.0.0.1:${server.port}');
      unawaited(() async {
        await for (final req in server) {
          final path = req.uri.path;
          if (path == '/api/ws') {
            activeWs = await WebSocketTransformer.upgrade(req);
            continue;
          }
          final rawBody = await utf8.decodeStream(req);
          final body = rawBody.isEmpty ? const <String, Object?>{} : (jsonDecode(rawBody) as Map).cast<String, Object?>();

          void sendJson(Object payload, {int status = 200}) {
            req.response
              ..statusCode = status
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(payload));
            unawaited(req.response.close());
          }

          if (path == '/api/health') {
            sendJson({'ok': true, 'version': '0.9.0'});
          } else if (path == '/api/memory' && req.method == 'GET') {
            sendJson({
              'files': [
                {'name': 'MEMORY.md', 'path': '~/.hermes/MEMORY.md', 'content': memoryContent},
              ],
            });
          } else if (path == '/api/memory/MEMORY.md' && req.method == 'PUT') {
            memoryContent = body['content'] as String? ?? '';
            sendJson({'file': {'name': 'MEMORY.md', 'content': memoryContent}});
          } else if (path == '/api/skills' && req.method == 'GET') {
            sendJson({
              'skills': [
                {
                  'id': 'pad8pro-audit',
                  'name': 'Pad 8 Pro UI Audit',
                  'description': 'Checks 3:2 breakpoints and Focus Pen interactions',
                  'enabled': true,
                },
              ],
            });
          } else if (path == '/api/cron' && req.method == 'POST') {
            sendJson({
              'job': {
                'id': 'cron-1',
                'name': body['name'],
                'schedule': body['schedule'],
                'prompt': body['prompt'],
                'enabled': true,
              },
            });
          } else if (path == '/api/checkpoints' && req.method == 'GET') {
            sendJson({
              'checkpoints': [
                {
                  'id': 'cp-101',
                  'createdAt': DateTime(2026, 12, 8, 18, 0).toIso8601String(),
                  'summary': 'Before Pad 8 Pro splitter refactor',
                  'changedFiles': ['app/lib/ui/shell/adaptive/adaptive_scaffold.dart'],
                },
              ],
            });
          } else if (path == '/api/checkpoints/cp-101/rollback' && req.method == 'POST') {
            rolledBackId = 'cp-101';
            sendJson({'ok': true});
          } else if (path == '/api/approvals/apr-77' && req.method == 'POST') {
            approvedId = 'apr-77';
            sendJson({'ok': true});
          } else if (path == '/api/sessions/sess-1/messages' && req.method == 'POST') {
            sendJson({'turnId': 't-9'});
            activeWs?.add(jsonEncode({'type': 'text_delta', 'sessionId': 'sess-1', 'delta': 'Hermes ready.'}));
            activeWs?.add(
              jsonEncode({
                'type': 'approval_required',
                'sessionId': 'sess-1',
                'requestId': 'apr-77',
                'actionKind': 'shell',
                'summary': 'Run pytest',
                'command': 'pytest -q',
              }),
            );
            activeWs?.add(jsonEncode({'type': 'turn_completed', 'sessionId': 'sess-1', 'turnId': 't-9'}));
          } else {
            sendJson({'error': 'not found'}, status: 404);
          }
        }
      }());
    });

    tearDown(() async {
      await activeWs?.close();
      await server.close(force: true);
    });

    test('manages Memory, Skills, Cron, Checkpoints rollback, and live WS turn + approval', () async {
      final client = HermesGatewayClient(HermesEndpointConfig(baseUri: baseUri, bearerToken: 'test-token'));
      final approvalCompleter = Completer<ApprovalRequest>();
      final deltaCompleter = Completer<String>();
      final sub = client.events.listen((e) {
        if (e is TextDeltaEvent && !deltaCompleter.isCompleted) deltaCompleter.complete(e.delta);
        if (e is ApprovalRequestedEvent && !approvalCompleter.isCompleted) approvalCompleter.complete(e.request);
      });

      await client.connect();

      final mem = await client.listMemoryDocuments();
      expect(mem.single.name, 'MEMORY.md');
      final saved = await client.saveMemoryDocument(name: 'MEMORY.md', content: '# Updated Memory');
      expect(saved.content, '# Updated Memory');

      final skills = await client.listSkills();
      expect(skills.single.id, 'pad8pro-audit');

      final job = await client.createCronJob(
        name: 'Nightly PR audit',
        schedule: '0 2 * * *',
        prompt: 'Review pending diffs',
      );
      expect(job.id, 'cron-1');

      final cps = await client.listCheckpoints();
      expect(cps.single.id, 'cp-101');
      await client.rollbackCheckpoint('cp-101');
      expect(rolledBackId, 'cp-101');

      final turnId = await client.startTurn(threadId: 'sess-1', prompt: 'Hello Hermes');
      expect(turnId, 't-9');
      expect(await deltaCompleter.future.timeout(const Duration(seconds: 5)), 'Hermes ready.');
      final apr = await approvalCompleter.future.timeout(const Duration(seconds: 5));
      expect(apr.requestId, 'apr-77');
      await client.respondApproval(requestId: apr.requestId, decision: ApprovalDecision.allowOnce);
      expect(approvedId, 'apr-77');

      await sub.cancel();
      await client.close();
    });
  });
}
