import 'engine_kind.dart';
import 'models.dart';

/// Unified real-time event hierarchy emitted by any [AgentEngineClient].
sealed class AgentEvent {
  const AgentEvent({required this.threadId, required this.timestamp});
  final String threadId;
  final DateTime timestamp;
}

final class ItemStartedEvent extends AgentEvent {
  const ItemStartedEvent({
    required super.threadId,
    required super.timestamp,
    required this.itemId,
    required this.kind,
    this.title,
  });
  final String itemId;
  final String kind;
  final String? title;
}

final class TextDeltaEvent extends AgentEvent {
  const TextDeltaEvent({
    required super.threadId,
    required super.timestamp,
    required this.itemId,
    required this.delta,
  });
  final String itemId;
  final String delta;
}

final class ReasoningDeltaEvent extends AgentEvent {
  const ReasoningDeltaEvent({
    required super.threadId,
    required super.timestamp,
    required this.itemId,
    required this.delta,
  });
  final String itemId;
  final String delta;
}

final class CommandOutputEvent extends AgentEvent {
  const CommandOutputEvent({
    required super.threadId,
    required super.timestamp,
    required this.itemId,
    required this.chunk,
    this.command,
  });
  final String itemId;
  final String chunk;
  final String? command;
}

final class FileDiffEvent extends AgentEvent {
  const FileDiffEvent({
    required super.threadId,
    required super.timestamp,
    required this.itemId,
    required this.filePath,
    required this.unifiedDiff,
  });
  final String itemId;
  final String filePath;
  final String unifiedDiff;
}

final class ApprovalRequestedEvent extends AgentEvent {
  const ApprovalRequestedEvent({
    required super.threadId,
    required super.timestamp,
    required this.request,
  });
  final ApprovalRequest request;
}

final class TurnCompletedEvent extends AgentEvent {
  const TurnCompletedEvent({
    required super.threadId,
    required super.timestamp,
    required this.turnId,
    this.status = 'completed',
    this.errorMessage,
  });
  final String turnId;
  final String status;
  final String? errorMessage;
}

final class LogStreamEvent extends AgentEvent {
  const LogStreamEvent({
    required super.threadId,
    required super.timestamp,
    required this.entry,
  });
  final EngineLogEntry entry;
}

/// Engine-agnostic contract implemented by DSH, Codex, and Hermes adapters.
abstract interface class AgentEngineClient {
  EngineKind get engineKind;
  EngineCapabilities get capabilities;
  Stream<AgentEvent> get events;

  Future<void> connect();
  Future<void> close();

  Future<List<AgentThread>> listThreads();
  Future<AgentThread> startThread({
    String? cwd,
    String? model,
    SandboxProfile sandbox = SandboxProfile.workspaceWrite,
  });
  Future<AgentThread> resumeThread(String threadId);
  Future<AgentThread> forkThread(String threadId);

  Future<String> startTurn({
    required String threadId,
    required String prompt,
  });
  Future<void> interruptTurn(String threadId);

  Future<void> respondApproval({
    required String requestId,
    required ApprovalDecision decision,
  });
}
