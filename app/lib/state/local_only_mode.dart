import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Build-time default for Workspace Pilot v2.0 Pure Local edition (Route A).
/// When enabled, all non-essential third-party cloud checks (update pings, forum,
/// remote relay console, star prompts, external Mermaid CDNs, DeepSeek-first login)
/// stay silent so the user's configured OpenAI relay is the sole outbound API.
const bool kDefaultLocalOnlyMode = bool.fromEnvironment('WORKSPACE_PILOT_LOCAL_ONLY', defaultValue: true);

class LocalOnlyModeController extends Notifier<bool> {
  static const _prefsKey = 'workspace_pilot_local_only_mode';

  @override
  bool build() {
    _load();
    return kDefaultLocalOnlyMode;
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getBool(_prefsKey);
      if (ref.mounted && saved != null) state = saved;
    } catch (_) {}
  }

  Future<void> setEnabled(bool enabled) async {
    state = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefsKey, enabled);
    } catch (_) {}
  }
}

final localOnlyModeProvider = NotifierProvider<LocalOnlyModeController, bool>(LocalOnlyModeController.new);
