import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class BiometricAuthOutcome {
  const BiometricAuthOutcome({required this.authenticated, this.reason = 'ok'});
  final bool authenticated;
  final String reason;
}

/// Optional Biometric / Device Credential gate for App Lock and high-risk ExecPolicy approvals
/// (modeled after `Hy4ri/hermes-mobile`).
class BiometricGate {
  const BiometricGate();

  static const _channel = MethodChannel('workspace_pilot/biometric');

  Future<bool> isAvailable() async {
    if (!Platform.isAndroid && !Platform.isIOS) return false;
    try {
      return (await _channel.invokeMethod<bool>('isAvailable')) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<BiometricAuthOutcome> authenticate({
    String title = 'Workspace Pilot 安全验证',
    String subtitle = '请验证生物识别或设备锁屏密码以放行高危操作',
  }) async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return const BiometricAuthOutcome(authenticated: true, reason: 'desktop_bypass');
    }
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>('authenticate', {
        'title': title,
        'subtitle': subtitle,
      });
      if (raw == null) return const BiometricAuthOutcome(authenticated: false, reason: 'no_response');
      return BiometricAuthOutcome(
        authenticated: raw['authenticated'] == true,
        reason: (raw['reason'] as String?) ?? 'unknown',
      );
    } on MissingPluginException {
      return const BiometricAuthOutcome(authenticated: true, reason: 'plugin_unavailable');
    } on PlatformException catch (e) {
      return BiometricAuthOutcome(authenticated: false, reason: e.message ?? 'platform_error');
    }
  }
}

final biometricGateProvider = Provider<BiometricGate>((ref) => const BiometricGate());
