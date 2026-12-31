import 'package:workspace_pilot_client/workspace_pilot_client.dart';
import 'package:flutter/services.dart';

/// Local data adapter. Owner UI enables the setting, observes WorkspacePilotPhoneSession,
/// and calls its explicit continue/stop actions; this file creates no widgets.
final class OhosPhoneNative implements WorkspacePilotPhoneNative {
  const OhosPhoneNative();
  static const _channel = MethodChannel('workspace_pilot/runtime');

  Future<Object?> _call(String method, [Map<String, Object?>? arguments]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } on MissingPluginException {
      throw const WorkspacePilotPhoneException('unsupported', 0);
    } on PlatformException catch (error) {
      final code = RegExp(r'^[a-z][a-z0-9_]{0,63}$').hasMatch(error.code) ? error.code : 'native_unavailable';
      throw WorkspacePilotPhoneException(code, 0);
    }
  }

  @override
  Future<WorkspacePilotPhoneOwner> attach() async => WorkspacePilotPhoneOwner.fromNative(await _call('phoneAttach', {'enabled': true}));

  @override
  Future<void> retire(WorkspacePilotPhoneOwner owner) async {
    await _call('phoneRetire', owner.nativeScope);
  }

  @override
  Future<WorkspacePilotPhoneResult> execute(WorkspacePilotPhoneClaim claim) async =>
      WorkspacePilotPhoneResult.fromJson(await _call('phoneExecute', claim.nativeIdentity));

  @override
  Future<WorkspacePilotPhoneResult> continueHandoff(WorkspacePilotPhoneClaim claim) async =>
      WorkspacePilotPhoneResult.fromJson(await _call('phoneHandoffContinue', claim.nativeIdentity));

  @override
  Future<bool?> cancel(WorkspacePilotPhoneClaim claim) async {
    final raw = await _call('phoneCancel', claim.nativeIdentity);
    if (raw is! Map ||
        raw.length != 1 ||
        !raw.containsKey('dispatched') ||
        raw['dispatched'] != null && raw['dispatched'] is! bool) {
      throw const WorkspacePilotProtocolException('Invalid native phone cancellation');
    }
    return raw['dispatched'] as bool?;
  }

  @override
  Future<WorkspacePilotPhoneCheck> check(WorkspacePilotPhoneClaim claim) async =>
      WorkspacePilotPhoneCheck.fromNative(await _call('phoneCheck', claim.nativeIdentity));
}
