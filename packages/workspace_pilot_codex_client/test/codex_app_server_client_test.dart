import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:workspace_pilot_agent_core/workspace_pilot_agent_core.dart';
import 'package:workspace_pilot_codex_client/workspace_pilot_codex_client.dart';
import 'package:test/test.dart';

void main() {
  group('ExecPolicyEvaluator', () {
    test(
      'auto-allows safe read-only rules and denies catastrophic commands',
      () {
        final policy = ExecPolicyEvaluator();
        expect(
          policy
              .evaluate(
                command: 'git status --short',
                sandbox: SandboxProfile.workspaceWrite,
              )
              .verdict,
          ExecPolicyVerdict.allow,
        );
        expect(
          policy
              .evaluate(command: 'rm -rf /', sandbox: SandboxProfile.fullAccess)
              .verdict,
          ExecPolicyVerdict.deny,
        );
        final risky = policy.evaluate(
          command: 'git push --force origin main',
          sandbox: SandboxProfile.workspaceWrite,
        );
        expect(risky.verdict, ExecPolicyVerdict.prompt);
        expect(risky.risk, ApprovalRiskLevel.critical);
      },
    );

    test('remembers user allow prefixes', () {
      final policy = ExecPolicyEvaluator();
      expect(
        policy
            .evaluate(
              command: 'flutter analyze',
              sandbox: SandboxProfile.workspaceWrite,
            )
            .verdict,
        ExecPolicyVerdict.prompt,
      );
      policy.rememberAllowPrefix('flutter analyze --no-pub');
      expect(
        policy
            .evaluate(
              command: 'flutter analyze --no-pub',
              sandbox: SandboxProfile.workspaceWrite,
            )
            .verdict,
        ExecPolicyVerdict.allow,
      );
    });

    test('does not allow prefix collisions or shell command chains', () {
      final policy = ExecPolicyEvaluator();
      expect(
        policy
            .evaluate(
              command: 'git status; rm -f ~/.bashrc',
              sandbox: SandboxProfile.workspaceWrite,
            )
            .verdict,
        ExecPolicyVerdict.prompt,
      );
      expect(
        policy
            .evaluate(
              command: 'git statusity',
              sandbox: SandboxProfile.workspaceWrite,
            )
            .verdict,
        ExecPolicyVerdict.prompt,
      );
      expect(
        policy
            .evaluate(
              command: 'cat \$(rm -f ~/.bashrc)',
              sandbox: SandboxProfile.workspaceWrite,
            )
            .verdict,
        ExecPolicyVerdict.prompt,
      );
    });
  });

  group('CodexAppServerClient over live WebSocket', () {
    late HttpServer server;
    late Uri wsUri;
    final serverReceivedApprovalResults = <Map<String, Object?>>[];
    final serverTurnInterruptParams = <String, Object?>{};

    setUp(() async {
      serverReceivedApprovalResults.clear();
      serverTurnInterruptParams.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      wsUri = Uri.parse('ws://127.0.0.1:${server.port}/rpc');
      unawaited(() async {
        await for (final req in server) {
          final ws = await WebSocketTransformer.upgrade(req);
          ws.listen((raw) {
            final msg = (jsonDecode(raw as String) as Map)
                .cast<String, Object?>();
            final id = msg['id'];
            final method = msg['method'];
            if (method == null && id != null) {
              // Bidirectional response from client for approval/request!
              serverReceivedApprovalResults.add(msg);
              return;
            }
            switch (method) {
              case 'initialize':
                ws.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {
                      'serverInfo': {'name': 'mock-codex'},
                    },
                  }),
                );
              case 'thread/start':
                ws.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {
                      'thread': {
                        'id': 'thr_1',
                        'title': 'Pad 8 Pro refactor',
                        'cwd': '/workspace',
                        'branch': 'feat/pad8pro',
                      },
                    },
                  }),
                );
              case 'thread/fork':
                ws.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {
                      'thread': {
                        'id': 'thr_1_fork',
                        'parentThreadId': 'thr_1',
                        'title': 'Pad 8 Pro refactor (fork)',
                      },
                    },
                  }),
                );
              case 'turn/start':
                ws.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {
                      'turn': {'id': 'turn_42', 'status': 'inProgress'},
                    },
                  }),
                );
                // Stream reasoning + text + diff + bidirectional approval request.
                ws.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'method': 'item/reasoning/delta',
                    'params': {
                      'threadId': 'thr_1',
                      'itemId': 'r1',
                      'delta': 'Checking layout...',
                    },
                  }),
                );
                ws.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'method': 'item/agentMessage/delta',
                    'params': {
                      'threadId': 'thr_1',
                      'itemId': 'm1',
                      'delta': 'Updated splitter.',
                    },
                  }),
                );
                ws.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'method': 'item/fileChange/diff',
                    'params': {
                      'threadId': 'thr_1',
                      'itemId': 'd1',
                      'path': 'lib/ui/shell/adaptive/adaptive_layout.dart',
                      'diff': '@@ -1,1 +1,1 @@\n-old\n+new',
                    },
                  }),
                );
                ws.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'id': 'srv-apr-99',
                    'method': 'item/commandExecution/requestApproval',
                    'params': {
                      'threadId': 'thr_1',
                      'kind': 'command',
                      'command': 'dart test packages/workspace_pilot_codex_client',
                      'summary': 'Run Codex client test suite',
                    },
                  }),
                );
              case 'turn/interrupt':
                serverTurnInterruptParams.addAll(
                  (msg['params'] as Map).cast<String, Object?>(),
                );
                ws.add(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': {}}));
                ws.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'method': 'turn/completed',
                    'params': {
                      'threadId': 'thr_1',
                      'turn': {
                        'id': 'turn_42',
                        'status': 'completed',
                        'error': null,
                      },
                    },
                  }),
                );
            }
          });
        }
      }());
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test(
      'completes handshake, thread/fork, streaming deltas, diff, and bidirectional approval',
      () async {
        final client = CodexAppServerClient(endpoint: wsUri);
        final received = <AgentEvent>[];
        final approvalCompleter = Completer<ApprovalRequest>();
        final doneCompleter = Completer<TurnCompletedEvent>();

        final sub = client.events.listen((ev) {
          received.add(ev);
          if (ev is ApprovalRequestedEvent && !approvalCompleter.isCompleted) {
            approvalCompleter.complete(ev.request);
          }
          if (ev is TurnCompletedEvent && !doneCompleter.isCompleted) {
            doneCompleter.complete(ev);
          }
        });

        await client.connect();
        final thread = await client.startThread(cwd: '/workspace');
        expect(thread.id, 'thr_1');
        expect(thread.worktreeBranch, 'feat/pad8pro');

        final forked = await client.forkThread(thread.id);
        expect(forked.id, 'thr_1_fork');
        expect(forked.parentThreadId, 'thr_1');

        final turnId = await client.startTurn(
          threadId: thread.id,
          prompt: 'Optimize split diff',
        );
        expect(turnId, 'turn_42');
        await client.interruptTurn(thread.id);

        final approval = await approvalCompleter.future.timeout(
          const Duration(seconds: 5),
        );
        expect(approval.command, 'dart test packages/workspace_pilot_codex_client');
        await client.respondApproval(
          requestId: approval.requestId,
          decision: ApprovalDecision.allowAndRememberRule,
        );

        final done = await doneCompleter.future.timeout(
          const Duration(seconds: 5),
        );
        expect(done.status, 'completed');

        // Wait briefly for server to record the bidirectional approval response.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(serverReceivedApprovalResults, hasLength(1));
        expect(serverReceivedApprovalResults.first['id'], 'srv-apr-99');
        expect(
          (serverReceivedApprovalResults.first['result'] as Map)['decision'],
          'acceptForSession',
        );
        expect(serverTurnInterruptParams, {
          'threadId': 'thr_1',
          'turnId': 'turn_42',
        });
        expect(
          received.whereType<FileDiffEvent>().first.filePath,
          'lib/ui/shell/adaptive/adaptive_layout.dart',
        );
        expect(
          received.whereType<TextDeltaEvent>().first.delta,
          'Updated splitter.',
        );

        await sub.cancel();
        await client.close();
      },
    );
  });
}
