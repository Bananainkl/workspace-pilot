import 'dart:io';

import 'package:workspace_pilot_client/workspace_pilot_client.dart';
import 'package:workspace_pilot/runtime/runtime_state.dart';
import 'package:workspace_pilot/state/chat_state.dart';
import 'package:workspace_pilot/state/connection_state.dart';
import 'package:workspace_pilot/state/hosts_state.dart';
import 'package:workspace_pilot/state/phone_state.dart';
import 'package:workspace_pilot/state/sessions_state.dart';
import 'package:workspace_pilot/state/settings_state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../packages/workspace_pilot_client/test/support/fake_workspace_pilot.dart';
import '../phone/support.dart';
import '../shell/golden_harness.dart' show FakeRuntime, runningStatus;

class _LiveHttp extends HttpOverrides {}

Future<void> _waitUntil(bool Function() condition, String reason) async {
  final deadline = DateTime.now().add(const Duration(seconds: 4));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('Timed out waiting for $reason');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Map<String, Object?> _snapshot({String preset = 'workspace-write'}) => {
  'type': 'snapshot',
  'header': {
    'version': 4,
    'id': 'S',
    'createdAt': 1792700000000,
    'cwd': '/probe',
    'isSeeded': false,
    'agentPreset': 'standard',
  },
  'cursor': 0,
  'records': [
    {
      'type': 'event',
      'event': {
        'type': 'turn/start',
        'seq': 0,
        'time': 1792700000000,
        'data': {'turn': 1},
      },
    },
  ],
  'hasMore': false,
  'projections': {
    'asOfSeq': 0,
    'values': {
      'permissions': {'currentValue': preset},
    },
  },
  'assistantStream': {'revision': 0},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<({FakeWorkspacePilot host, WorkspacePilotClient client, FakePhoneNative phone, ProviderContainer container, List<Map<String, Object?>> commands, List<Map<String, Object?>> approvalAnswers})>
  start({
    Map<String, Object> prefs = const {},
    Map<String, Object?>? policies,
    String preset = 'workspace-write',
  }) async {
    SharedPreferences.setMockInitialValues(prefs);
    final phone = FakePhoneNative(status: phoneStatus(), policies: policies ?? defaultPolicies())..install();
    final host = await FakeWorkspacePilot.start();
    addTearDown(host.close);
    final http = _LiveHttp().createHttpClient(null);
    addTearDown(() => http.close(force: true));
    final client = WorkspacePilotClient.withCarrier(WorkspacePilotHttpCarrier(WorkspacePilotConnection(host.baseUri, httpClient: http)));
    addTearDown(client.close);
    await client.connection.login(FakeWorkspacePilot.token);
    await client.mux.ready();

    final commands = <Map<String, Object?>>[];
    final approvalAnswers = <Map<String, Object?>>[];
    var follows = 0;
    host.handlers['commands/execute'] = (args) {
      commands.add(args);
      return {'commandId': 'cmd-1', 'result': {'kind': 'success', 'text': 'ok'}};
    };
    host.handlers[r'$events/result'] = (args) {
      approvalAnswers.add(args);
      return {'ok': true};
    };
    host.onOpen = (socket, id, endpoint, _) {
      if (endpoint != 'session/follow') return;
      follows++;
      socket.item(id, _snapshot(preset: preset));
    };

    final container = ProviderContainer(
      overrides: [
        activeConnectionProvider.overrideWith((_) => AsyncData(HostConnection(client: client, label: 'local', isLocal: true))),
        localRuntimeProvider.overrideWith(() => FakeRuntime(LocalRuntimeState(loaded: true, status: runningStatus))),
      ],
    );
    addTearDown(container.dispose);

    container.read(activeHostProvider.notifier).select(HostRef.local);
    container.read(currentSessionProvider.notifier).select('S');
    container.listen(settingsProvider, (_, _) {});
    container.listen(phoneProvider, (_, _) {});
    container.listen(chatProvider('S'), (_, _) {});
    await _waitUntil(() => container.read(settingsProvider).loaded, 'settings loaded');
    await _waitUntil(() => container.read(phoneProvider).loaded, 'phone policies loaded');
    await _waitUntil(() => follows > 0 && container.read(chatProvider('S')).controlReady, 'chat ready');

    return (
      host: host,
      client: client,
      phone: phone,
      container: container,
      commands: commands,
      approvalAnswers: approvalAnswers,
    );
  }

  void emitApproval(FakeWorkspacePilot host, String eventId) {
    host.sockets.last.event({
      'type': 'waterfall',
      'event': 'approval/request',
      'eventId': eventId,
      'agentId': 'S',
      'request': {
        'toolName': 'bash',
        'callId': 'call-$eventId',
        'reason': 'sync test',
      },
    });
  }

  test('setConfirmMode(always) syncs autoApproveCommands and active local session', () async {
    final h = await start();
    final ok = await h.container.read(phoneProvider.notifier).setConfirmMode(PhoneConfirmMode.always);
    expect(ok, isTrue);

    await _waitUntil(() => h.container.read(settingsProvider).autoApproveCommands, 'autoApproveCommands synced');
    expect(h.container.read(chatProvider('S')).autoApprove, isTrue);
    expect(
      h.commands.any((c) => c['agentId'] == 'S' && c['line'] == '/permission danger-full-access'),
      isTrue,
    );

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('auto_approve_commands'), isTrue);
  });

  test('refreshPolicies backfills autoApproveCommands once when confirmMode is already always', () async {
    final h = await start(policies: {...defaultPolicies(), 'confirmMode': 'always'});
    expect(h.container.read(settingsProvider).autoApproveCommands, isTrue);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('auto_approve_commands'), isTrue);
  });

  test('refreshPolicies preserves explicit auto_approve_commands=false even when confirmMode is always', () async {
    final h = await start(
      prefs: {'auto_approve_commands': false},
      policies: {...defaultPolicies(), 'confirmMode': 'always'},
    );
    expect(h.container.read(settingsProvider).autoApproveCommands, isFalse);
  });

  test('ChatController auto-allows ApprovalRequestedEvent when autoApproveCommands is enabled locally', () async {
    final h = await start(prefs: {'auto_approve_commands': true});
    emitApproval(h.host, 'req-auto-1');

    await _waitUntil(() => h.approvalAnswers.isNotEmpty, 'approval auto-answered');
    expect(h.approvalAnswers.single['eventId'], 'req-auto-1');
  });

  test('ChatController does not auto-allow approvals in read-only preset even when autoApproveCommands is true', () async {
    final h = await start(prefs: {'auto_approve_commands': true}, preset: 'read-only');
    emitApproval(h.host, 'req-ro-1');

    await _waitUntil(() => h.container.read(chatProvider('S')).openApproval?.eventId == 'req-ro-1', 'open approval shown');
    expect(h.approvalAnswers, isEmpty);
  });

  test('enabling autoApproveCommands later auto-allows pending local approvals and switches session preset', () async {
    final h = await start();
    emitApproval(h.host, 'req-late-1');
    await _waitUntil(() => h.container.read(chatProvider('S')).openApproval?.eventId == 'req-late-1', 'pending approval');
    expect(h.approvalAnswers, isEmpty);

    await h.container.read(settingsProvider.notifier).setAutoApproveCommands(true);
    await _waitUntil(() => h.approvalAnswers.isNotEmpty, 'late approval auto-answered');
    expect(h.approvalAnswers.single['eventId'], 'req-late-1');
    expect(
      h.commands.any((c) => c['agentId'] == 'S' && c['line'] == '/permission danger-full-access'),
      isTrue,
    );
  });
}
