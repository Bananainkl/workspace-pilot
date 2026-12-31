import 'dart:async';
import 'dart:io';

import 'package:workspace_pilot_agent_core/workspace_pilot_agent_core.dart';
import 'package:workspace_pilot_codex_client/workspace_pilot_codex_client.dart';
import 'package:workspace_pilot_hermes_client/workspace_pilot_hermes_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ops/local_ops_service.dart';
import '../runtime/local_paths.dart';
import '../runtime/multi_engine_channel.dart';
import '../security/biometric_gate.dart';
import 'hosts_state.dart';
import 'workbench_state.dart';

enum EngineLinkStatus { disconnected, connecting, connected, error }

/// Combined multi-engine workstation state for Codex (`app-server`) and Hermes (`gateway`),
/// running cleanly alongside the baseline DSH engine without breaking any existing DSH flows.
@immutable
class MultiEngineState {
  const MultiEngineState({
    this.activeEngine = EngineKind.dsh,
    this.inventory = const LocalEngineInventory(),
    this.codexEndpoint = 'ws://127.0.0.1:4500',
    this.codexStatus = EngineLinkStatus.disconnected,
    this.codexError,
    this.codexSandbox = SandboxProfile.workspaceWrite,
    this.codexThreads = const [],
    this.codexWorktrees = const [],
    this.hermesEndpoint = 'http://127.0.0.1:18789',
    this.hermesStatus = EngineLinkStatus.disconnected,
    this.hermesError,
    this.hermesThreads = const [],
    this.memoryDocs = const [],
    this.skills = const [],
    this.cronJobs = const [],
    this.checkpoints = const [],
    this.gatewayChannels = const [],
    this.pendingApprovals = const [],
    this.logs = const [],
    this.requireBiometricForHighRisk = false,
  });

  final EngineKind activeEngine;
  final LocalEngineInventory inventory;

  final String codexEndpoint;
  final EngineLinkStatus codexStatus;
  final String? codexError;
  final SandboxProfile codexSandbox;
  final List<AgentThread> codexThreads;
  final List<WorktreeInfo> codexWorktrees;

  final String hermesEndpoint;
  final EngineLinkStatus hermesStatus;
  final String? hermesError;
  final List<AgentThread> hermesThreads;
  final List<MemoryDocument> memoryDocs;
  final List<SkillDescriptor> skills;
  final List<CronJobSpec> cronJobs;
  final List<CheckpointSnapshot> checkpoints;
  final List<HermesGatewayChannelStatus> gatewayChannels;

  final List<ApprovalRequest> pendingApprovals;
  final List<EngineLogEntry> logs;
  final bool requireBiometricForHighRisk;

  MultiEngineState copyWith({
    EngineKind? activeEngine,
    LocalEngineInventory? inventory,
    String? codexEndpoint,
    EngineLinkStatus? codexStatus,
    String? codexError,
    bool clearCodexError = false,
    SandboxProfile? codexSandbox,
    List<AgentThread>? codexThreads,
    List<WorktreeInfo>? codexWorktrees,
    String? hermesEndpoint,
    EngineLinkStatus? hermesStatus,
    String? hermesError,
    bool clearHermesError = false,
    List<AgentThread>? hermesThreads,
    List<MemoryDocument>? memoryDocs,
    List<SkillDescriptor>? skills,
    List<CronJobSpec>? cronJobs,
    List<CheckpointSnapshot>? checkpoints,
    List<HermesGatewayChannelStatus>? gatewayChannels,
    List<ApprovalRequest>? pendingApprovals,
    List<EngineLogEntry>? logs,
    bool? requireBiometricForHighRisk,
  }) => MultiEngineState(
    activeEngine: activeEngine ?? this.activeEngine,
    inventory: inventory ?? this.inventory,
    codexEndpoint: codexEndpoint ?? this.codexEndpoint,
    codexStatus: codexStatus ?? this.codexStatus,
    codexError: clearCodexError ? null : (codexError ?? this.codexError),
    codexSandbox: codexSandbox ?? this.codexSandbox,
    codexThreads: codexThreads ?? this.codexThreads,
    codexWorktrees: codexWorktrees ?? this.codexWorktrees,
    hermesEndpoint: hermesEndpoint ?? this.hermesEndpoint,
    hermesStatus: hermesStatus ?? this.hermesStatus,
    hermesError: clearHermesError ? null : (hermesError ?? this.hermesError),
    hermesThreads: hermesThreads ?? this.hermesThreads,
    memoryDocs: memoryDocs ?? this.memoryDocs,
    skills: skills ?? this.skills,
    cronJobs: cronJobs ?? this.cronJobs,
    checkpoints: checkpoints ?? this.checkpoints,
    gatewayChannels: gatewayChannels ?? this.gatewayChannels,
    pendingApprovals: pendingApprovals ?? this.pendingApprovals,
    logs: logs ?? this.logs,
    requireBiometricForHighRisk: requireBiometricForHighRisk ?? this.requireBiometricForHighRisk,
  );
}

class MultiEngineController extends Notifier<MultiEngineState> {
  static const _codexUrlKey = 'workspace_pilot_codex_endpoint';
  static const _hermesUrlKey = 'workspace_pilot_hermes_endpoint';
  static const _codexTokenSecretKey = 'workspace_pilot_codex_bearer_token';
  static const _hermesTokenSecretKey = 'workspace_pilot_hermes_bearer_token';
  static const _biometricHighRiskKey = 'workspace_pilot_biometric_high_risk';
  static const _maxLogs = 250;

  CodexAppServerClient? _codex;
  HermesGatewayClient? _hermes;
  StreamSubscription<AgentEvent>? _codexSub;
  StreamSubscription<AgentEvent>? _hermesSub;

  LocalOpsService get _localOps {
    final ws = LocalPaths.workspace;
    final root = ws.isNotEmpty ? ws : Directory.systemTemp.path;
    return LocalOpsService(workspaceRoot: root);
  }

  @override
  MultiEngineState build() {
    ref.onDispose(() {
      unawaited(_codexSub?.cancel());
      unawaited(_hermesSub?.cancel());
      unawaited(_codex?.close());
      unawaited(_hermes?.close());
    });
    unawaited(_bootstrap());
    return const MultiEngineState();
  }

  Future<void> _bootstrap() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final inv = await ref.read(multiEngineChannelProvider).inventory();
      if (!ref.mounted) return;
      state = state.copyWith(
        inventory: inv,
        codexEndpoint: prefs.getString(_codexUrlKey) ?? state.codexEndpoint,
        hermesEndpoint: prefs.getString(_hermesUrlKey) ?? state.hermesEndpoint,
        requireBiometricForHighRisk: prefs.getBool(_biometricHighRiskKey) ?? false,
      );
      await refreshLocalOps();
    } catch (_) {}
  }

  /// Refreshes Route A pure-local Memory, Skills, Git Worktrees, and `/rollback`
  /// Checkpoints directly from the tablet filesystem (zero external servers needed).
  Future<void> refreshLocalOps() async {
    try {
      final ops = _localOps;
      final results = await Future.wait([
        ops.listMemoryDocuments().catchError((_) => const <MemoryDocument>[]),
        ops.listSkills().catchError((_) => const <SkillDescriptor>[]),
        ops.listCheckpoints().catchError((_) => const <CheckpointSnapshot>[]),
        ops.listWorktrees().catchError((_) => const <WorktreeInfo>[]),
      ]);
      if (!ref.mounted) return;
      state = state.copyWith(
        memoryDocs: _hermes == null ? results[0] as List<MemoryDocument> : state.memoryDocs,
        skills: _hermes == null ? results[1] as List<SkillDescriptor> : state.skills,
        checkpoints: _hermes == null ? results[2] as List<CheckpointSnapshot> : state.checkpoints,
        codexWorktrees: _codex == null ? results[3] as List<WorktreeInfo> : state.codexWorktrees,
      );
    } catch (_) {}
  }

  Future<void> createLocalCheckpoint({required String summary}) async {
    final cp = await _localOps.createCheckpoint(summary: summary);
    if (!ref.mounted) return;
    state = state.copyWith(checkpoints: [cp, ...state.checkpoints]);
    _appendLog('info', 'local', 'Created local checkpoint ${cp.id} (${cp.changedFiles.length} files)');
  }

  Future<void> createLocalSkill({
    required String name,
    required String description,
    required String instructions,
  }) async {
    final skill = await _localOps.createLocalSkill(name: name, description: description, instructions: instructions);
    if (!ref.mounted) return;
    state = state.copyWith(skills: [...state.skills, skill]);
    _appendLog('info', 'local', 'Created local skill "${skill.name}"');
  }

  Future<void> refreshInventory() async {
    final inv = await ref.read(multiEngineChannelProvider).inventory();
    if (ref.mounted) state = state.copyWith(inventory: inv);
  }

  void selectActiveEngine(EngineKind engine) {
    state = state.copyWith(activeEngine: engine);
  }

  Future<void> setRequireBiometricForHighRisk(bool enabled) async {
    state = state.copyWith(requireBiometricForHighRisk: enabled);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_biometricHighRiskKey, enabled);
    } catch (_) {}
  }

  // ── Codex (`openai/codex` app-server) ──

  Future<void> connectCodex({required String endpoint, String? bearerToken}) async {
    await disconnectCodex();
    final trimmed = endpoint.trim();
    CodexAppServerClient? connectingClient;
    StreamSubscription<AgentEvent>? connectingSubscription;
    state = state.copyWith(codexEndpoint: trimmed, codexStatus: EngineLinkStatus.connecting, clearCodexError: true);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_codexUrlKey, trimmed);
      final secrets = ref.read(secretStoreProvider);
      if (bearerToken != null) {
        if (bearerToken.trim().isEmpty) {
          await secrets.delete(_codexTokenSecretKey);
        } else {
          await secrets.write(_codexTokenSecretKey, bearerToken.trim());
        }
      }
      final savedToken = bearerToken ?? await secrets.read(_codexTokenSecretKey);
      final client = CodexAppServerClient(
        endpoint: Uri.parse(trimmed),
        bearerToken: savedToken,
        defaultSandbox: state.codexSandbox,
      );
      connectingClient = client;
      _codexSub = client.events.listen(_onEngineEvent);
      connectingSubscription = _codexSub;
      await client.connect();
      _codex = client;
      connectingClient = null;
      connectingSubscription = null;
      final threads = await client.listThreads().catchError((_) => const <AgentThread>[]);
      final worktrees = await client.listWorktrees().catchError((_) => const <WorktreeInfo>[]);
      if (!ref.mounted) return;
      state = state.copyWith(
        codexStatus: EngineLinkStatus.connected,
        codexThreads: threads,
        codexWorktrees: worktrees,
        activeEngine: EngineKind.codex,
      );
      _appendLog('info', 'codex', 'Connected to Codex app-server at $trimmed');
    } catch (e) {
      await connectingSubscription?.cancel();
      if (identical(_codexSub, connectingSubscription)) _codexSub = null;
      await connectingClient?.close();
      if (!ref.mounted) return;
      state = state.copyWith(codexStatus: EngineLinkStatus.error, codexError: e.toString());
      _appendLog('error', 'codex', 'Connect failed: $e');
    }
  }

  Future<void> disconnectCodex() async {
    await _codexSub?.cancel();
    _codexSub = null;
    await _codex?.close();
    _codex = null;
    if (ref.mounted) {
      state = state.copyWith(
        codexStatus: EngineLinkStatus.disconnected,
        codexThreads: const [],
        codexWorktrees: const [],
      );
    }
  }

  Future<void> startLocalCodexPack() async {
    final res = await ref.read(multiEngineChannelProvider).startEngine(EngineKind.codex);
    await refreshInventory();
    if (res.ok && res.endpoint != null) {
      await connectCodex(endpoint: res.endpoint!);
    } else if (ref.mounted) {
      state = state.copyWith(codexStatus: EngineLinkStatus.error, codexError: res.error ?? 'start_failed');
    }
  }

  Future<void> setCodexSandbox(SandboxProfile profile) async {
    state = state.copyWith(codexSandbox: profile);
    try {
      await _codex?.setSandboxProfile(profile);
      _appendLog('info', 'codex', 'Sandbox profile switched to ${profile.wireValue}');
    } catch (e) {
      _appendLog('warn', 'codex', 'Sandbox update failed: $e');
    }
  }

  Future<void> createCodexWorktree({required String branch, String? baseRef}) async {
    final client = _codex;
    final WorktreeInfo? wt;
    if (client != null) {
      wt = await client.createWorktree(branch: branch, baseRef: baseRef);
    } else {
      wt = await _localOps.createWorktree(branch: branch, baseRef: baseRef);
    }
    if (wt == null || !ref.mounted) return;
    state = state.copyWith(codexWorktrees: [...state.codexWorktrees, wt]);
    _appendLog('info', client != null ? 'codex' : 'local', 'Created Git worktree ${wt.branch} at ${wt.path}');
  }

  // ── Hermes (`NousResearch/hermes-agent` gateway) ──

  Future<void> connectHermes({required String endpoint, String? bearerToken}) async {
    await disconnectHermes();
    final trimmed = endpoint.trim();
    state = state.copyWith(hermesEndpoint: trimmed, hermesStatus: EngineLinkStatus.connecting, clearHermesError: true);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_hermesUrlKey, trimmed);
      final secrets = ref.read(secretStoreProvider);
      if (bearerToken != null) {
        if (bearerToken.trim().isEmpty) {
          await secrets.delete(_hermesTokenSecretKey);
        } else {
          await secrets.write(_hermesTokenSecretKey, bearerToken.trim());
        }
      }
      final savedToken = bearerToken ?? await secrets.read(_hermesTokenSecretKey);
      final client = HermesGatewayClient(HermesEndpointConfig(baseUri: Uri.parse(trimmed), bearerToken: savedToken));
      _hermesSub = client.events.listen(_onEngineEvent);
      await client.connect();
      _hermes = client;
      if (!ref.mounted) return;
      state = state.copyWith(hermesStatus: EngineLinkStatus.connected);
      _appendLog('info', 'hermes', 'Connected to Hermes gateway at $trimmed');
      await refreshHermesOps();
    } catch (e) {
      if (!ref.mounted) return;
      state = state.copyWith(hermesStatus: EngineLinkStatus.error, hermesError: e.toString());
      _appendLog('error', 'hermes', 'Connect failed: $e');
    }
  }

  Future<void> disconnectHermes() async {
    await _hermesSub?.cancel();
    _hermesSub = null;
    await _hermes?.close();
    _hermes = null;
    if (ref.mounted) {
      state = state.copyWith(hermesStatus: EngineLinkStatus.disconnected);
    }
  }

  Future<void> startLocalHermesPack() async {
    final res = await ref.read(multiEngineChannelProvider).startEngine(EngineKind.hermes);
    await refreshInventory();
    if (res.ok && res.endpoint != null) {
      await connectHermes(endpoint: res.endpoint!);
    } else if (ref.mounted) {
      state = state.copyWith(hermesStatus: EngineLinkStatus.error, hermesError: res.error ?? 'start_failed');
    }
  }

  Future<void> refreshHermesOps() async {
    final client = _hermes;
    if (client == null) return;
    final results = await Future.wait([
      client.listThreads().catchError((_) => const <AgentThread>[]),
      client.listMemoryDocuments().catchError((_) => const <MemoryDocument>[]),
      client.listSkills().catchError((_) => const <SkillDescriptor>[]),
      client.listCronJobs().catchError((_) => const <CronJobSpec>[]),
      client.listCheckpoints().catchError((_) => const <CheckpointSnapshot>[]),
      client.listGatewayChannels().catchError((_) => const <HermesGatewayChannelStatus>[]),
    ]);
    if (!ref.mounted) return;
    state = state.copyWith(
      hermesThreads: results[0] as List<AgentThread>,
      memoryDocs: results[1] as List<MemoryDocument>,
      skills: results[2] as List<SkillDescriptor>,
      cronJobs: results[3] as List<CronJobSpec>,
      checkpoints: results[4] as List<CheckpointSnapshot>,
      gatewayChannels: results[5] as List<HermesGatewayChannelStatus>,
    );
  }

  Future<void> saveMemoryDocument(String name, String content) async {
    final client = _hermes;
    final MemoryDocument saved;
    if (client != null) {
      saved = await client.saveMemoryDocument(name: name, content: content);
    } else {
      saved = await _localOps.saveMemoryDocument(name: name, content: content);
    }
    if (!ref.mounted) return;
    final next = [
      for (final d in state.memoryDocs) d.name == saved.name ? saved : d,
      if (!state.memoryDocs.any((d) => d.name == saved.name)) saved,
    ];
    state = state.copyWith(memoryDocs: next);
    _appendLog('info', client != null ? 'hermes' : 'local', 'Saved memory file ${saved.name}');
  }

  Future<void> toggleSkill(String skillId, bool enabled) async {
    final client = _hermes;
    if (client != null) {
      await client.setSkillEnabled(skillId, enabled);
    } else {
      await _localOps.setSkillEnabled(skillId, enabled);
    }
    if (!ref.mounted) return;
    state = state.copyWith(
      skills: [
        for (final s in state.skills)
          s.id == skillId
              ? SkillDescriptor(
                  id: s.id,
                  name: s.name,
                  description: s.description,
                  enabled: enabled,
                  source: s.source,
                  tags: s.tags,
                )
              : s,
      ],
    );
  }

  Future<void> createCronJob({
    required String name,
    required String schedule,
    required String prompt,
    String? deliveryTarget,
  }) async {
    final client = _hermes;
    if (client == null) return;
    final job = await client.createCronJob(
      name: name,
      schedule: schedule,
      prompt: prompt,
      deliveryTarget: deliveryTarget,
    );
    if (!ref.mounted) return;
    state = state.copyWith(cronJobs: [...state.cronJobs, job]);
    _appendLog('info', 'hermes', 'Created cron job "${job.name}" (${job.schedule})');
  }

  Future<void> deleteCronJob(String jobId) async {
    final client = _hermes;
    if (client == null) return;
    await client.deleteCronJob(jobId);
    if (!ref.mounted) return;
    state = state.copyWith(
      cronJobs: [
        for (final j in state.cronJobs)
          if (j.id != jobId) j,
      ],
    );
  }

  Future<void> rollbackCheckpoint(String checkpointId) async {
    final client = _hermes;
    if (client != null) {
      await client.rollbackCheckpoint(checkpointId);
      _appendLog('warn', 'hermes', 'Executed /rollback to checkpoint $checkpointId');
      await refreshHermesOps();
    } else {
      final restored = await _localOps.rollbackCheckpoint(checkpointId);
      _appendLog('warn', 'local', 'Executed local /rollback $checkpointId (restored $restored files)');
      await refreshLocalOps();
    }
  }

  // ── Shared Bidirectional Approval Gate ──

  Future<bool> respondApproval(ApprovalRequest req, ApprovalDecision decision) async {
    if (decision != ApprovalDecision.deny &&
        state.requireBiometricForHighRisk &&
        (req.risk == ApprovalRiskLevel.high || req.risk == ApprovalRiskLevel.critical)) {
      final auth = await ref
          .read(biometricGateProvider)
          .authenticate(title: '高危命令生物识别确认', subtitle: req.command ?? req.summary);
      if (!auth.authenticated) {
        _appendLog('warn', req.engine.name, 'Biometric check failed/cancelled for ${req.requestId}');
        return false;
      }
    }
    if (req.engine == EngineKind.codex) {
      await _codex?.respondApproval(requestId: req.requestId, decision: decision);
    } else if (req.engine == EngineKind.hermes) {
      await _hermes?.respondApproval(requestId: req.requestId, decision: decision);
    }
    if (!ref.mounted) return true;
    state = state.copyWith(
      pendingApprovals: [
        for (final a in state.pendingApprovals)
          if (a.requestId != req.requestId) a,
      ],
    );
    _appendLog('info', req.engine.name, 'Approval ${req.requestId} -> ${decision.wireValue}');
    return true;
  }

  void _onEngineEvent(AgentEvent event) {
    if (!ref.mounted) return;
    switch (event) {
      case ApprovalRequestedEvent(:final request):
        state = state.copyWith(pendingApprovals: [...state.pendingApprovals, request]);
        _appendLog('warn', request.engine.name, 'Approval requested: ${request.summary}');
      case FileDiffEvent(:final filePath, :final unifiedDiff):
        ref.read(workbenchProvider.notifier).openDiff(title: filePath, diffText: unifiedDiff);
      case LogStreamEvent(:final entry):
        _appendLogEntry(entry);
      case CommandOutputEvent(:final command, :final chunk):
        _appendLog('debug', 'exec', '${command ?? 'cmd'}: ${chunk.trim()}');
      default:
        break;
    }
  }

  void _appendLog(String level, String source, String message) {
    _appendLogEntry(EngineLogEntry(timestamp: DateTime.now(), level: level, source: source, message: message));
  }

  void _appendLogEntry(EngineLogEntry entry) {
    if (!ref.mounted) return;
    final next = [...state.logs, entry];
    state = state.copyWith(logs: next.length > _maxLogs ? next.sublist(next.length - _maxLogs) : next);
  }
}

final multiEngineProvider = NotifierProvider<MultiEngineController, MultiEngineState>(MultiEngineController.new);
