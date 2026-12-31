import 'package:workspace_pilot_agent_core/workspace_pilot_agent_core.dart';
import 'package:test/test.dart';

void main() {
  test('EngineKind parses known engines and falls back safely to dsh', () {
    expect(EngineKind.parse('codex'), EngineKind.codex);
    expect(EngineKind.parse('hermes'), EngineKind.hermes);
    expect(EngineKind.parse('dsh'), EngineKind.dsh);
    expect(EngineKind.parse('unknown'), EngineKind.dsh);
  });

  test('SandboxProfile round-trips wire values', () {
    for (final profile in SandboxProfile.values) {
      expect(SandboxProfile.parse(profile.wireValue), profile);
    }
    expect(SandboxProfile.parse(null), SandboxProfile.workspaceWrite);
  });

  test('EngineCapabilities presets reflect each engine feature set', () {
    expect(EngineCapabilities.dshDefaults.supportsPhoneControl, isTrue);
    expect(EngineCapabilities.codexDefaults.supportsThreadFork, isTrue);
    expect(EngineCapabilities.codexDefaults.supportsGitWorktree, isTrue);
    expect(EngineCapabilities.hermesDefaults.supportsMemoryFiles, isTrue);
    expect(EngineCapabilities.hermesDefaults.supportsCheckpoints, isTrue);
  });
}
