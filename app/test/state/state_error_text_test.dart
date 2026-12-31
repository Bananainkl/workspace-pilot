import 'package:workspace_pilot/state/artifact_files.dart';
import 'package:workspace_pilot/state/engine_settings_state.dart';
import 'package:workspace_pilot/state/plugins_state.dart';
import 'package:workspace_pilot/state/providers_state.dart';
import 'package:workspace_pilot/state/session_export.dart';
import 'package:workspace_pilot_client/workspace_pilot_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final error in <Object>[
    const WorkspacePilotRemoteException('foo/bar', 'English text'),
    const WorkspacePilotHttpException(500, 'boom'),
    StateError('private failure'),
  ]) {
    test('state error text does not expose $error', () {
      final plugin = describePluginError(error);
      for (final text in [
        describeProviderError(error),
        describeSettingsError(error),
        plugin.title,
        plugin.message,
        sessionExportErrorText(error),
        artifactErrorText(error),
      ]) {
        expect(text, isNot(matches(RegExp(r'[A-Za-z]+(?:Exception|Error)'))));
        expect(text, isNot(contains('English text')));
        expect(text, isNot(contains('boom')));
        expect(text, isNot(contains('private failure')));
      }
    });
  }
  test('offline copy is consistent', () {
    const error = WorkspacePilotTransportException('private timeout');
    expect(describeProviderError(error), '没能连上引擎');
    expect(describeSettingsError(error), '没能连上引擎');
    expect(describePluginError(error).message, '没能连上引擎');
    expect(sessionExportErrorText(error), '没能连上引擎');
    expect(artifactErrorText(error), '没能连上引擎');
  });
}
