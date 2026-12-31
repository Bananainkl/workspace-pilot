import 'dart:async';

import 'package:workspace_pilot_client/workspace_pilot_client.dart';

import '../l10n/l10n.dart';

/// The link to the engine broke, or never came up.
bool engineUnreachable(Object error) =>
    error is WorkspacePilotTransportException ||
    error is WorkspacePilotCarrierLostException ||
    error is WorkspacePilotClosedException ||
    error is TimeoutException;

/// The reasons every page words the same way: the link, the sign-in, a
/// conversation that is gone, and recognized gateway failures. Null for anything else;
/// each page then says it its own way, or says nothing.
String? engineErrorReason(Object error) => switch (error) {
  _ when engineUnreachable(error) => appL10n.commonEngineUnreachable,
  WorkspacePilotCarrierRefusedException() || WorkspacePilotHttpException(statusCode: 401 || 403) => appL10n.stateEngineAuthFailed,
  WorkspacePilotRemoteException(code: 'session/not-found') => appL10n.stateChatMissing,
  WorkspacePilotRemoteException(code: 'session/format-unsupported') => appL10n.stateChatFormatUnsupported,
  WorkspacePilotRemoteException(
    code: 'gateway/service-unavailable' || 'gateway/context-unavailable' || 'gateway/lookup-unavailable',
  ) =>
    appL10n.stateEngineServiceUnavailable,
  WorkspacePilotRemoteException(
    code: 'gateway/definition-unavailable' || 'gateway/invocation-unavailable' || 'gateway/method-unavailable',
  ) =>
    appL10n.stateEngineOperationUnavailable,
  WorkspacePilotRemoteException(code: 'gateway/cancelled') => appL10n.commonCancelled,
  WorkspacePilotRemoteException(code: 'gateway/peer-disposed') => appL10n.commonEngineUnreachable,
  WorkspacePilotRemoteException(code: 'gateway/method-not-found' || 'gateway/not-found') => appL10n.stateEngineUnsupported,
  _ => null,
};
