import 'dart:async';

import 'package:workspace_pilot_remote/workspace_pilot_remote.dart';
import 'package:test/test.dart';

import 'support/fake_remote.dart';

void main() {
  late FakeRemoteServer server;
  late RemoteAccount account;
  late MemorySecretStore secrets;
  late Map<String, RemoteHost> targets;

  setUp(() async {
    server = await FakeRemoteServer.start();
    addTearDown(server.close);
    for (final name in ['Previous', 'Alpha', 'Beta']) {
      final host = await FakeRemoteHost.start(server, name: name);
      addTearDown(host.close);
    }
    secrets = MemorySecretStore();
    account = RemoteAccount(secrets: secrets, serverUrl: server.url);
    addTearDown(account.close);
    await account.loginWithPassword(FakeRemoteServer.account, FakeRemoteServer.password);
    targets = {for (final host in await account.listHosts()) host.name: host};
  });

  Future<Object> select(String name, {void Function(RemoteConnectionState)? onState}) =>
      account.connectHost(targets[name]!, onState: onState, timeout: const Duration(seconds: 5)).then<Object>((client) {
        addTearDown(client.close);
        return client;
      }, onError: (Object error) => error);

  test('sequential selections retire the old client and publish the ready one', () async {
    final alpha = await select('Alpha') as WorkspacePilotClient;
    final beta = await select('Beta') as WorkspacePilotClient;
    expect(alpha.mux.state, WorkspacePilotConnectionState.closed);
    expect(beta.mux.state, WorkspacePilotConnectionState.connected);
    expect(account.activeClient, same(beta));
    expect(server.protocolErrors, isEmpty);
  });

  test('the newest selection wins while the previous client is retiring', () async {
    final previous = await select('Previous') as WorkspacePilotClient;
    final published = <String>[];
    final states = account.connectionStates.listen((state) {
      if (state.phase == RemoteConnectionPhase.connecting) published.add(state.hostId);
    });
    addTearDown(states.cancel);
    // The next choice is made during the real session's close, before Alpha can open.
    final beta = previous.remoteCarrier!.states
        .firstWhere((state) => state.phase == RemoteConnectionPhase.closed)
        .then((_) => select('Beta'));
    final alpha = await select('Alpha');
    final last = await beta;
    expect(published, [targets['Beta']!.id]);
    expect(alpha, isA<RemoteConnectException>());
    expect(last, isA<WorkspacePilotClient>());
    expect(account.activeClient, same(last));
    expect((last as WorkspacePilotClient).mux.state, WorkspacePilotConnectionState.connected);
    expect(server.protocolErrors, isEmpty);
  });

  test('only the last selection may open while the account restores', () async {
    await account.close();
    account = RemoteAccount(secrets: secrets, serverUrl: server.url);
    addTearDown(account.close);
    final alphaStates = <RemoteConnectionState>[];
    final selections = await Future.wait([select('Alpha', onState: alphaStates.add), select('Beta')]);
    expect(alphaStates, isEmpty);
    expect(selections.first, isA<RemoteConnectException>());
    expect(selections.last, isA<WorkspacePilotClient>());
    expect(account.activeClient, same(selections.last));
    expect(server.protocolErrors, isEmpty);
  });

  for (final action in ['close', 'logout']) {
    test('$action retires a selection still waiting for the previous client', () async {
      final previous = await select('Previous') as WorkspacePilotClient;
      final states = <RemoteConnectionState>[];
      final retired = previous.remoteCarrier!.states
          .firstWhere((state) => state.phase == RemoteConnectionPhase.closed)
          .then((_) => action == 'close' ? account.close() : account.logout());
      final alpha = await select('Alpha', onState: states.add);
      await retired;
      expect(states, isEmpty);
      expect(alpha, isA<RemoteConnectException>());
      expect(account.activeClient, isNull);
      if (action == 'logout') expect(await account.currentUser(), isNull);
      expect(server.protocolErrors, isEmpty);
    });
  }
}
