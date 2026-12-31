import 'dart:async';

import 'package:workspace_pilot_agent_core/workspace_pilot_agent_core.dart';

import 'exec_policy.dart';
import 'json_rpc.dart';

/// Pending Server -> Client approval entry holding the original JSON-RPC request id.
class _PendingServerApproval {
  const _PendingServerApproval({required this.rpcId, required this.request});

  final Object rpcId;
  final ApprovalRequest request;
}

/// Experimental Dart client for Codex `app-server` over its TCP WebSocket transport.
///
/// OpenAI currently documents stdio as the supported local-app transport and marks TCP
/// WebSocket as unsupported for production workloads. This adapter is not the Android
/// production transport and does not by itself provide an operating-system sandbox.
class CodexAppServerClient implements AgentEngineClient {
  CodexAppServerClient({
    required Uri endpoint,
    String? bearerToken,
    SandboxProfile defaultSandbox = SandboxProfile.workspaceWrite,
    ExecPolicyEvaluator? execPolicy,
    this.clientName = 'Workspace Pilot',
    this.clientVersion = '2.0.0',
  }) : _transport = BidirectionalJsonRpcTransport(
         uri: endpoint,
         bearerToken: bearerToken,
       ),
       _sandbox = defaultSandbox,
       execPolicy = execPolicy ?? ExecPolicyEvaluator();

  CodexAppServerClient.stdio({
    required String executable,
    List<String> arguments = const ['app-server', '--stdio'],
    Map<String, String>? environment,
    String? workingDirectory,
    SandboxProfile defaultSandbox = SandboxProfile.workspaceWrite,
    ExecPolicyEvaluator? execPolicy,
    this.clientName = 'Workspace Pilot',
    this.clientVersion = '2.0.0',
  }) : _transport = StdioJsonRpcTransport(
         executable: executable,
         arguments: arguments,
         environment: environment,
         workingDirectory: workingDirectory,
       ),
       _sandbox = defaultSandbox,
       execPolicy = execPolicy ?? ExecPolicyEvaluator();

  final JsonRpcTransport _transport;
  final ExecPolicyEvaluator execPolicy;
  final String clientName;
  final String clientVersion;

  SandboxProfile _sandbox;
  SandboxProfile get sandbox => _sandbox;

  final _events = StreamController<AgentEvent>.broadcast();
  final Map<String, _PendingServerApproval> _pendingApprovals = {};
  final Set<String> _threadAllowedPrefixes = {};
  final Map<String, String> _activeTurnIds = {};

  StreamSubscription<JsonRpcNotification>? _notifSub;
  StreamSubscription<JsonRpcServerRequest>? _reqSub;
  int _approvalSeq = 0;

  @override
  EngineKind get engineKind => EngineKind.codex;

  @override
  EngineCapabilities get capabilities => EngineCapabilities.codexDefaults;

  @override
  Stream<AgentEvent> get events => _events.stream;

  @override
  Future<void> connect() async {
    try {
      await _transport.connect();
      _notifSub ??= _transport.notifications.listen(_handleNotification);
      _reqSub ??= _transport.serverRequests.listen(_handleServerRequest);
      await _transport.call('initialize', {
        'clientInfo': {'name': clientName, 'version': clientVersion},
        'capabilities': {'approvals': true, 'diffs': true, 'worktrees': true},
      });
      _transport.notify('initialized');
    } catch (_) {
      await close();
      rethrow;
    }
  }

  @override
  Future<void> close() async {
    await _notifSub?.cancel();
    await _reqSub?.cancel();
    _notifSub = null;
    _reqSub = null;
    _pendingApprovals.clear();
    await _transport.close();
    await _events.close();
  }

  Future<void> setSandboxProfile(SandboxProfile profile) async {
    _sandbox = profile;
    if (_transport.isConnected) {
      await _transport.call('sandbox/setPolicy', {
        'sandbox': profile.wireValue,
      });
    }
  }

  @override
  Future<List<AgentThread>> listThreads() async {
    final res = await _transport.call('thread/list');
    final list = _extractList(res, 'threads');
    return [for (final item in list) _parseThread(item)];
  }

  @override
  Future<AgentThread> startThread({
    String? cwd,
    String? model,
    SandboxProfile sandbox = SandboxProfile.workspaceWrite,
  }) async {
    _sandbox = sandbox;
    final res = await _transport.call('thread/start', {
      if (cwd != null && cwd.isNotEmpty) 'cwd': cwd,
      if (model != null && model.isNotEmpty) 'model': model,
      'sandbox': sandbox.wireValue,
    });
    return _parseThread(_extractThreadMap(res));
  }

  @override
  Future<AgentThread> resumeThread(String threadId) async {
    final res = await _transport.call('thread/resume', {'threadId': threadId});
    return _parseThread(_extractThreadMap(res));
  }

  @override
  Future<AgentThread> forkThread(String threadId) async {
    final res = await _transport.call('thread/fork', {'threadId': threadId});
    return _parseThread(_extractThreadMap(res));
  }

  @override
  Future<String> startTurn({
    required String threadId,
    required String prompt,
  }) async {
    final res = await _transport.call('turn/start', {
      'threadId': threadId,
      'input': [
        {'type': 'text', 'text': prompt},
      ],
    });
    if (res is Map) {
      final turnId =
          res['turnId'] ??
          (res['turn'] is Map ? (res['turn'] as Map)['id'] : null);
      if (turnId is String && turnId.isNotEmpty) {
        _activeTurnIds[threadId] = turnId;
        return turnId;
      }
    }
    throw const FormatException(
      'Codex app-server turn/start response did not include a turn id',
    );
  }

  @override
  Future<void> interruptTurn(String threadId) async {
    final turnId = _activeTurnIds[threadId];
    if (turnId == null)
      throw StateError('No active Codex turn for thread "$threadId"');
    await _transport.call('turn/interrupt', {
      'threadId': threadId,
      'turnId': turnId,
    });
  }

  /// Lists Git worktrees exposed by the Codex workspace host.
  Future<List<WorktreeInfo>> listWorktrees({String? cwd}) async {
    final res = await _transport.call('worktree/list', {
      if (cwd != null) 'cwd': cwd,
    });
    final list = _extractList(res, 'worktrees');
    return [
      for (final m in list)
        WorktreeInfo(
          path: (m['path'] as String?) ?? '',
          branch: (m['branch'] as String?) ?? 'detached',
          headCommit: m['headCommit'] as String?,
          isMain: m['isMain'] == true,
          isBare: m['isBare'] == true,
          linkedThreadId: m['threadId'] as String?,
        ),
    ];
  }

  /// Creates an isolated Git worktree for parallel agent coding.
  Future<WorktreeInfo> createWorktree({
    required String branch,
    String? baseRef,
    String? cwd,
  }) async {
    final res = await _transport.call('worktree/create', {
      'branch': branch,
      if (baseRef != null) 'baseRef': baseRef,
      if (cwd != null) 'cwd': cwd,
    });
    final m = (res is Map)
        ? res.cast<String, Object?>()
        : const <String, Object?>{};
    return WorktreeInfo(
      path: (m['path'] as String?) ?? '',
      branch: (m['branch'] as String?) ?? branch,
      headCommit: m['headCommit'] as String?,
      linkedThreadId: m['threadId'] as String?,
    );
  }

  @override
  Future<void> respondApproval({
    required String requestId,
    required ApprovalDecision decision,
  }) async {
    final pending = _pendingApprovals.remove(requestId);
    if (pending == null) return;
    final cmd = pending.request.command;
    if (decision == ApprovalDecision.allowAndRememberRule && cmd != null) {
      execPolicy.rememberAllowPrefix(cmd);
    } else if (decision == ApprovalDecision.allowForThread && cmd != null) {
      _threadAllowedPrefixes.add('${pending.request.threadId}::$cmd');
    }
    _transport.respondResult(pending.rpcId, {
      'decision': switch (decision) {
        ApprovalDecision.allowOnce => 'accept',
        ApprovalDecision.allowForThread ||
        ApprovalDecision.allowAndRememberRule => 'acceptForSession',
        ApprovalDecision.deny => 'decline',
      },
    });
  }

  void _handleServerRequest(JsonRpcServerRequest req) {
    if (req.method == 'approval/request' ||
        req.method == 'item/commandExecution/requestApproval' ||
        req.method == 'item/fileChange/requestApproval') {
      final p = req.params;
      final threadId = (p['threadId'] as String?) ?? '';
      final isFileChange = req.method == 'item/fileChange/requestApproval';
      final actionKind =
          (p['kind'] as String?) ??
          (p['actionKind'] as String?) ??
          (isFileChange ? 'file_write' : 'command');
      final command = p['command'] as String?;
      final targetPath = (p['path'] as String?) ?? (p['targetPath'] as String?);
      final diffPreview = p['diff'] as String?;
      final summary =
          (p['summary'] as String?) ?? command ?? targetPath ?? actionKind;

      // Check thread-scoped allowance first.
      if (command != null &&
          _threadAllowedPrefixes.contains('$threadId::$command')) {
        _transport.respondResult(req.id, {'decision': 'acceptForSession'});
        return;
      }

      // Run client-side ExecPolicy defense-in-depth evaluation.
      final assessment = execPolicy.evaluate(
        command: command,
        sandbox: _sandbox,
        actionKind: actionKind,
      );
      if (assessment.verdict == ExecPolicyVerdict.allow) {
        _transport.respondResult(req.id, {'decision': 'accept'});
        return;
      }
      if (assessment.verdict == ExecPolicyVerdict.deny) {
        _transport.respondResult(req.id, {'decision': 'decline'});
        return;
      }

      final requestId = 'codex-apr-${++_approvalSeq}';
      final approval = ApprovalRequest(
        requestId: requestId,
        threadId: threadId,
        engine: EngineKind.codex,
        actionKind: actionKind,
        summary: summary,
        command: command,
        targetPath: targetPath,
        diffPreview: diffPreview,
        risk: assessment.risk,
        reason: assessment.reason,
      );
      _pendingApprovals[requestId] = _PendingServerApproval(
        rpcId: req.id,
        request: approval,
      );
      _events.add(
        ApprovalRequestedEvent(
          threadId: threadId,
          timestamp: DateTime.now(),
          request: approval,
        ),
      );
      return;
    }

    _transport.respondError(
      req.id,
      -32601,
      'Unsupported client method: ${req.method}',
    );
  }

  void _handleNotification(JsonRpcNotification notif) {
    final now = DateTime.now();
    final p = notif.params;
    final threadId = (p['threadId'] as String?) ?? '';
    final itemId = (p['itemId'] as String?) ?? (p['id'] as String?) ?? '';

    switch (notif.method) {
      case 'item/started':
        final item = p['item'] is Map
            ? (p['item']! as Map).cast<String, Object?>()
            : p;
        _events.add(
          ItemStartedEvent(
            threadId: threadId,
            timestamp: now,
            itemId: (item['id'] as String?) ?? itemId,
            kind: (item['type'] as String?) ?? 'unknown',
            title: item['title'] as String?,
          ),
        );
      case 'item/agentMessage/delta':
        _events.add(
          TextDeltaEvent(
            threadId: threadId,
            timestamp: now,
            itemId: itemId,
            delta: (p['delta'] as String?) ?? '',
          ),
        );
      case 'item/reasoning/delta':
        _events.add(
          ReasoningDeltaEvent(
            threadId: threadId,
            timestamp: now,
            itemId: itemId,
            delta: (p['delta'] as String?) ?? '',
          ),
        );
      case 'item/commandExecution/outputDelta':
        _events.add(
          CommandOutputEvent(
            threadId: threadId,
            timestamp: now,
            itemId: itemId,
            chunk: (p['delta'] as String?) ?? (p['output'] as String?) ?? '',
            command: p['command'] as String?,
          ),
        );
      case 'item/fileChange/diff' || 'turn/diff/updated':
        _events.add(
          FileDiffEvent(
            threadId: threadId,
            timestamp: now,
            itemId: itemId,
            filePath:
                (p['path'] as String?) ??
                (p['filePath'] as String?) ??
                'workspace.diff',
            unifiedDiff: (p['diff'] as String?) ?? '',
          ),
        );
      case 'turn/completed':
        final turn = p['turn'] is Map
            ? (p['turn']! as Map).cast<String, Object?>()
            : p;
        final turnError = turn['error'];
        final errorMessage = turnError is Map
            ? turnError['message'] as String?
            : turnError as String?;
        final turnId =
            (turn['id'] as String?) ?? (p['turnId'] as String?) ?? '';
        if (turnId.isNotEmpty && _activeTurnIds[threadId] == turnId)
          _activeTurnIds.remove(threadId);
        _events.add(
          TurnCompletedEvent(
            threadId: threadId,
            timestamp: now,
            turnId: turnId,
            status: (turn['status'] as String?) ?? 'completed',
            errorMessage: errorMessage,
          ),
        );
      default:
        _events.add(
          LogStreamEvent(
            threadId: threadId,
            timestamp: now,
            entry: EngineLogEntry(
              timestamp: now,
              level: 'debug',
              source: 'codex',
              message: '${notif.method}: $p',
            ),
          ),
        );
    }
  }

  static Map<String, Object?> _extractThreadMap(Object? res) {
    if (res is Map) {
      final m = res.cast<String, Object?>();
      if (m['thread'] is Map)
        return (m['thread']! as Map).cast<String, Object?>();
      return m;
    }
    return const {};
  }

  static List<Map<String, Object?>> _extractList(Object? res, String key) {
    if (res is List) {
      return [
        for (final e in res)
          if (e is Map) e.cast<String, Object?>(),
      ];
    }
    if (res is Map && res[key] is List) {
      return [
        for (final e in (res[key] as List))
          if (e is Map) e.cast<String, Object?>(),
      ];
    }
    return const [];
  }

  static AgentThread _parseThread(Map<String, Object?> m) {
    final updatedRaw = m['updatedAt'];
    DateTime? updated;
    if (updatedRaw is int) {
      updated = DateTime.fromMillisecondsSinceEpoch(updatedRaw);
    } else if (updatedRaw is String) {
      updated = DateTime.tryParse(updatedRaw);
    }
    return AgentThread(
      id: (m['id'] as String?) ?? (m['threadId'] as String?) ?? '',
      engine: EngineKind.codex,
      title:
          (m['title'] as String?) ??
          (m['preview'] as String?) ??
          'Codex Thread',
      cwd: m['cwd'] as String?,
      updatedAt: updated,
      running: m['running'] == true,
      parentThreadId: m['parentThreadId'] as String?,
      worktreeBranch: m['branch'] as String?,
    );
  }
}
