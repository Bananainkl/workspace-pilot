import 'package:workspace_pilot_client/workspace_pilot_client.dart';
import 'package:test/test.dart';

import 'support/fake_workspace_pilot.dart';

void main() {
  test('rejectQuestion settles the pending event with the existing rejected outcome', () async {
    final host = await FakeWorkspacePilot.start();
    final connection = WorkspacePilotConnection(host.baseUri);
    final client = WorkspacePilotClient(connection);
    addTearDown(() async {
      await client.close();
      await host.close();
    });
    await connection.login(FakeWorkspacePilot.token);
    Map<String, Object?>? seen;
    host.handlers[r'$events/result'] = (args) {
      seen = args;
      return {'ok': true};
    };
    const request = UserQuestionRequest(eventId: 'q', sessionId: 's', questions: []);
    final cancelled = client.hostEvents.where((e) => e is HostRequestCancelledEvent).first;
    await client.rejectQuestion(request, code: 'ASK_CANCELLED', message: 'The user declined to answer this question.');
    expect((await cancelled as HostRequestCancelledEvent).eventId, 'q');
    expect(seen!['eventId'], 'q');
    expect(seen!['outcome'], {
      'kind': 'rejected',
      'error': {
        'name': 'UserQuestionError',
        'message': 'The user declined to answer this question.',
        'code': 'ASK_CANCELLED',
      },
    });
  });
}
