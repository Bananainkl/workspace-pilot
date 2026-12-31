import 'engine_kind.dart';

/// Unified conversation/thread descriptor across DSH, Codex, and Hermes.
class AgentThread {
  const AgentThread({
    required this.id,
    required this.engine,
    required this.title,
    this.cwd,
    this.updatedAt,
    this.running = false,
    this.parentThreadId,
    this.worktreeBranch,
  });

  final String id;
  final EngineKind engine;
  final String title;
  final String? cwd;
  final DateTime? updatedAt;
  final bool running;
  final String? parentThreadId;
  final String? worktreeBranch;
}

/// Risk level computed by `ExecPolicy` or host safety gates.
enum ApprovalRiskLevel { low, medium, high, critical }

/// User decision returned for a bidirectional approval request.
enum ApprovalDecision {
  allowOnce('allow_once'),
  allowForThread('allow_thread'),
  allowAndRememberRule('allow_remember'),
  deny('deny');

  const ApprovalDecision(this.wireValue);
  final String wireValue;
}

/// Bidirectional approval prompt sent by an engine before running a tool/command/write.
class ApprovalRequest {
  const ApprovalRequest({
    required this.requestId,
    required this.threadId,
    required this.engine,
    required this.actionKind,
    required this.summary,
    this.command,
    this.targetPath,
    this.diffPreview,
    this.risk = ApprovalRiskLevel.medium,
    this.reason,
  });

  final String requestId;
  final String threadId;
  final EngineKind engine;
  final String actionKind;
  final String summary;
  final String? command;
  final String? targetPath;
  final String? diffPreview;
  final ApprovalRiskLevel risk;
  final String? reason;
}

/// Git worktree descriptor for parallel Codex / multi-agent branch isolation.
class WorktreeInfo {
  const WorktreeInfo({
    required this.path,
    required this.branch,
    this.headCommit,
    this.isMain = false,
    this.isBare = false,
    this.linkedThreadId,
  });

  final String path;
  final String branch;
  final String? headCommit;
  final bool isMain;
  final bool isBare;
  final String? linkedThreadId;
}

/// Curated cross-session memory document (Hermes `MEMORY.md`, `USER.md`, etc.).
class MemoryDocument {
  const MemoryDocument({
    required this.name,
    required this.path,
    required this.content,
    this.updatedAt,
  });

  final String name;
  final String path;
  final String content;
  final DateTime? updatedAt;
}

/// Open-standard skill descriptor (`agentskills.io`, Hermes Skills, DSH Skills).
class SkillDescriptor {
  const SkillDescriptor({
    required this.id,
    required this.name,
    required this.description,
    this.enabled = true,
    this.source = 'local',
    this.tags = const [],
  });

  final String id;
  final String name;
  final String description;
  final bool enabled;
  final String source;
  final List<String> tags;
}

/// Scheduled autonomous task (Hermes natural-language / cron scheduler).
class CronJobSpec {
  const CronJobSpec({
    required this.id,
    required this.name,
    required this.schedule,
    required this.prompt,
    this.enabled = true,
    this.deliveryTarget,
    this.lastRunAt,
    this.lastStatus,
  });

  final String id;
  final String name;
  final String schedule;
  final String prompt;
  final bool enabled;
  final String? deliveryTarget;
  final DateTime? lastRunAt;
  final String? lastStatus;
}

/// File-modifying rollback checkpoint snapshot (Hermes `/rollback`).
class CheckpointSnapshot {
  const CheckpointSnapshot({
    required this.id,
    required this.createdAt,
    required this.summary,
    this.changedFiles = const [],
  });

  final String id;
  final DateTime createdAt;
  final String summary;
  final List<String> changedFiles;
}

/// Structured live engine telemetry log entry.
class EngineLogEntry {
  const EngineLogEntry({
    required this.timestamp,
    required this.level,
    required this.source,
    required this.message,
  });

  final DateTime timestamp;
  final String level;
  final String source;
  final String message;
}
