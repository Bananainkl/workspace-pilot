/// Supported AI agent runtime engines in Workspace Pilot v2.0.
enum EngineKind {
  /// Workspace Pilot (native local runtime + Android phone control).
  dsh,

  /// OpenAI Codex (`openai/codex` `codex-rs/app-server` JSON-RPC 2.0 protocol).
  codex,

  /// NousResearch Hermes Agent (REST + WS/SSE gateway, Memory, Skills, Cron, Rollback).
  hermes;

  String get displayName => switch (this) {
    EngineKind.dsh => 'DSH',
    EngineKind.codex => 'Codex',
    EngineKind.hermes => 'Hermes',
  };

  static EngineKind parse(String? raw) => switch (raw) {
    'codex' => EngineKind.codex,
    'hermes' => EngineKind.hermes,
    _ => EngineKind.dsh,
  };
}

/// Execution sandbox profile modeled after OpenAI Codex's defense-in-depth tiers.
enum SandboxProfile {
  readOnly('read-only'),
  workspaceWrite('workspace-write'),
  fullAccess('danger-full-access');

  const SandboxProfile(this.wireValue);
  final String wireValue;

  static SandboxProfile parse(String? raw) {
    for (final v in values) {
      if (v.wireValue == raw || v.name == raw) return v;
    }
    return SandboxProfile.workspaceWrite;
  }
}

/// Declares which high-level workstation capabilities an engine backend supports.
class EngineCapabilities {
  const EngineCapabilities({
    this.supportsThreadFork = false,
    this.supportsGitWorktree = false,
    this.supportsSandboxProfiles = false,
    this.supportsExecPolicy = false,
    this.supportsMemoryFiles = false,
    this.supportsSkillsHub = false,
    this.supportsCronScheduler = false,
    this.supportsCheckpoints = false,
    this.supportsPhoneControl = false,
    this.supportsLiveLogs = false,
  });

  final bool supportsThreadFork;
  final bool supportsGitWorktree;
  final bool supportsSandboxProfiles;
  final bool supportsExecPolicy;
  final bool supportsMemoryFiles;
  final bool supportsSkillsHub;
  final bool supportsCronScheduler;
  final bool supportsCheckpoints;
  final bool supportsPhoneControl;
  final bool supportsLiveLogs;

  static const dshDefaults = EngineCapabilities(
    supportsSkillsHub: true,
    supportsCronScheduler: true,
    supportsPhoneControl: true,
    supportsLiveLogs: true,
  );

  static const codexDefaults = EngineCapabilities(
    supportsThreadFork: true,
    supportsGitWorktree: true,
    supportsSandboxProfiles: true,
    supportsExecPolicy: true,
    supportsSkillsHub: true,
    supportsLiveLogs: true,
  );

  static const hermesDefaults = EngineCapabilities(
    supportsMemoryFiles: true,
    supportsSkillsHub: true,
    supportsCronScheduler: true,
    supportsCheckpoints: true,
    supportsLiveLogs: true,
  );
}
