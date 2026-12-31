import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:workspace_pilot_agent_core/workspace_pilot_agent_core.dart';

import 'hermes_auth.dart';

/// Error raised when the Hermes Agent gateway returns a non-2xx HTTP status.
class HermesApiException implements Exception {
  const HermesApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'HermesApiException($statusCode): $message';
}

/// Health snapshot for Hermes multi-platform messaging bridges (Telegram/WhatsApp/Discord/etc.).
class HermesGatewayChannelStatus {
  const HermesGatewayChannelStatus({
    required this.platform,
    required this.connected,
    this.accountLabel,
    this.lastActivityAt,
  });

  final String platform;
  final bool connected;
  final String? accountLabel;
  final DateTime? lastActivityAt;
}

/// Pure-Dart client for NousResearch Hermes Agent gateways (REST + WebSocket stream).
class HermesGatewayClient implements AgentEngineClient {
  HermesGatewayClient(this.config);

  final HermesEndpointConfig config;

  HttpClient? _http;
  WebSocket? _ws;
  StreamSubscription<Object?>? _wsSub;
  final _events = StreamController<AgentEvent>.broadcast();

  @override
  EngineKind get engineKind => EngineKind.hermes;

  @override
  EngineCapabilities get capabilities => EngineCapabilities.hermesDefaults;

  @override
  Stream<AgentEvent> get events => _events.stream;

  HttpClient get _client => _http ??= config.createHttpClient();

  @override
  Future<void> connect() async {
    await _requestJson('GET', '/api/health');
    try {
      final wsUri = config.resolveWebSocket('/api/ws');
      final headers = <String, Object>{
        if (config.bearerToken != null && config.bearerToken!.isNotEmpty)
          'Authorization': 'Bearer ${config.bearerToken}',
      };
      _ws = await WebSocket.connect(wsUri.toString(), headers: headers, customClient: _client);
      _wsSub = _ws!.listen(_handleWsFrame, onError: (_) {}, cancelOnError: false);
    } catch (_) {
      // Allow REST-only Ops mode even if the gateway does not expose /api/ws.
    }
  }

  @override
  Future<void> close() async {
    await _wsSub?.cancel();
    _wsSub = null;
    await _ws?.close();
    _ws = null;
    _http?.close(force: true);
    _http = null;
    await _events.close();
  }

  // ── Core AgentEngineClient (Sessions / Turns / Approvals) ──

  @override
  Future<List<AgentThread>> listThreads() async {
    final json = await _requestJson('GET', '/api/sessions');
    final items = _extractList(json, 'sessions');
    return [for (final m in items) _parseThread(m)];
  }

  @override
  Future<AgentThread> startThread({
    String? cwd,
    String? model,
    SandboxProfile sandbox = SandboxProfile.workspaceWrite,
  }) async {
    final json = await _requestJson('POST', '/api/sessions', {
      if (cwd != null && cwd.isNotEmpty) 'cwd': cwd,
      if (model != null && model.isNotEmpty) 'model': model,
    });
    return _parseThread(_extractMap(json, 'session'));
  }

  @override
  Future<AgentThread> resumeThread(String threadId) async {
    final json = await _requestJson('GET', '/api/sessions/${Uri.encodeComponent(threadId)}');
    return _parseThread(_extractMap(json, 'session'));
  }

  @override
  Future<AgentThread> forkThread(String threadId) async {
    final json = await _requestJson('POST', '/api/sessions/${Uri.encodeComponent(threadId)}/fork');
    return _parseThread(_extractMap(json, 'session'));
  }

  @override
  Future<String> startTurn({
    required String threadId,
    required String prompt,
  }) async {
    final json = await _requestJson('POST', '/api/sessions/${Uri.encodeComponent(threadId)}/messages', {
      'content': prompt,
    });
    if (json is Map && json['turnId'] is String) return json['turnId'] as String;
    return 'hermes-turn-${DateTime.now().millisecondsSinceEpoch}';
  }

  @override
  Future<void> interruptTurn(String threadId) async {
    await _requestJson('POST', '/api/sessions/${Uri.encodeComponent(threadId)}/stop');
  }

  @override
  Future<void> respondApproval({
    required String requestId,
    required ApprovalDecision decision,
  }) async {
    await _requestJson('POST', '/api/approvals/${Uri.encodeComponent(requestId)}', {
      'approved': decision != ApprovalDecision.deny,
      'scope': decision.wireValue,
    });
  }

  // ── Hermes Ops Surface: Memory / Skills / Cron / Checkpoints / Gateways ──

  Future<List<MemoryDocument>> listMemoryDocuments() async {
    final json = await _requestJson('GET', '/api/memory');
    final list = _extractList(json, 'files');
    return [
      for (final m in list)
        MemoryDocument(
          name: (m['name'] as String?) ?? 'MEMORY.md',
          path: (m['path'] as String?) ?? (m['name'] as String?) ?? 'MEMORY.md',
          content: (m['content'] as String?) ?? '',
          updatedAt: _parseTime(m['updatedAt']),
        ),
    ];
  }

  Future<MemoryDocument> saveMemoryDocument({
    required String name,
    required String content,
  }) async {
    final json = await _requestJson('PUT', '/api/memory/${Uri.encodeComponent(name)}', {
      'content': content,
    });
    final m = _extractMap(json, 'file');
    return MemoryDocument(
      name: (m['name'] as String?) ?? name,
      path: (m['path'] as String?) ?? name,
      content: (m['content'] as String?) ?? content,
      updatedAt: _parseTime(m['updatedAt']) ?? DateTime.now(),
    );
  }

  Future<List<SkillDescriptor>> listSkills() async {
    final json = await _requestJson('GET', '/api/skills');
    final list = _extractList(json, 'skills');
    return [
      for (final m in list)
        SkillDescriptor(
          id: (m['id'] as String?) ?? (m['name'] as String?) ?? '',
          name: (m['name'] as String?) ?? '',
          description: (m['description'] as String?) ?? '',
          enabled: m['enabled'] != false,
          source: (m['source'] as String?) ?? 'agentskills.io',
          tags: [
            if (m['tags'] is List)
              for (final t in m['tags'] as List)
                if (t is String) t,
          ],
        ),
    ];
  }

  Future<void> setSkillEnabled(String skillId, bool enabled) async {
    await _requestJson('PATCH', '/api/skills/${Uri.encodeComponent(skillId)}', {'enabled': enabled});
  }

  Future<SkillDescriptor> promoteSessionToSkill({
    required String sessionId,
    required String name,
    required String description,
  }) async {
    final json = await _requestJson('POST', '/api/skills/from-session', {
      'sessionId': sessionId,
      'name': name,
      'description': description,
    });
    final m = _extractMap(json, 'skill');
    return SkillDescriptor(
      id: (m['id'] as String?) ?? name,
      name: (m['name'] as String?) ?? name,
      description: (m['description'] as String?) ?? description,
      enabled: true,
      source: 'self-evolved',
    );
  }

  Future<List<CronJobSpec>> listCronJobs() async {
    final json = await _requestJson('GET', '/api/cron');
    final list = _extractList(json, 'jobs');
    return [
      for (final m in list)
        CronJobSpec(
          id: (m['id'] as String?) ?? '',
          name: (m['name'] as String?) ?? 'Scheduled Task',
          schedule: (m['schedule'] as String?) ?? '',
          prompt: (m['prompt'] as String?) ?? '',
          enabled: m['enabled'] != false,
          deliveryTarget: m['deliveryTarget'] as String?,
          lastRunAt: _parseTime(m['lastRunAt']),
          lastStatus: m['lastStatus'] as String?,
        ),
    ];
  }

  Future<CronJobSpec> createCronJob({
    required String name,
    required String schedule,
    required String prompt,
    String? deliveryTarget,
  }) async {
    final json = await _requestJson('POST', '/api/cron', {
      'name': name,
      'schedule': schedule,
      'prompt': prompt,
      if (deliveryTarget != null && deliveryTarget.isNotEmpty) 'deliveryTarget': deliveryTarget,
    });
    final m = _extractMap(json, 'job');
    return CronJobSpec(
      id: (m['id'] as String?) ?? 'cron-${DateTime.now().millisecondsSinceEpoch}',
      name: (m['name'] as String?) ?? name,
      schedule: (m['schedule'] as String?) ?? schedule,
      prompt: (m['prompt'] as String?) ?? prompt,
      enabled: m['enabled'] != false,
      deliveryTarget: (m['deliveryTarget'] as String?) ?? deliveryTarget,
    );
  }

  Future<void> deleteCronJob(String jobId) async {
    await _requestJson('DELETE', '/api/cron/${Uri.encodeComponent(jobId)}');
  }

  Future<List<CheckpointSnapshot>> listCheckpoints() async {
    final json = await _requestJson('GET', '/api/checkpoints');
    final list = _extractList(json, 'checkpoints');
    return [
      for (final m in list)
        CheckpointSnapshot(
          id: (m['id'] as String?) ?? '',
          createdAt: _parseTime(m['createdAt']) ?? DateTime.now(),
          summary: (m['summary'] as String?) ?? '',
          changedFiles: [
            if (m['changedFiles'] is List)
              for (final f in m['changedFiles'] as List)
                if (f is String) f,
          ],
        ),
    ];
  }

  Future<void> rollbackCheckpoint(String checkpointId) async {
    await _requestJson('POST', '/api/checkpoints/${Uri.encodeComponent(checkpointId)}/rollback');
  }

  Future<List<HermesGatewayChannelStatus>> listGatewayChannels() async {
    final json = await _requestJson('GET', '/api/gateway/channels');
    final list = _extractList(json, 'channels');
    return [
      for (final m in list)
        HermesGatewayChannelStatus(
          platform: (m['platform'] as String?) ?? 'unknown',
          connected: m['connected'] == true,
          accountLabel: m['accountLabel'] as String?,
          lastActivityAt: _parseTime(m['lastActivityAt']),
        ),
    ];
  }

  // ── Internal HTTP + WS Plumbing ──

  Future<Object?> _requestJson(String method, String path, [Map<String, Object?>? body]) async {
    final uri = config.resolveHttp(path);
    final req = await _client.openUrl(method, uri).timeout(config.requestTimeout);
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (config.bearerToken != null && config.bearerToken!.isNotEmpty) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${config.bearerToken}');
    }
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    final res = await req.close().timeout(config.requestTimeout);
    final raw = await utf8.decodeStream(res).timeout(config.requestTimeout);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw HermesApiException(res.statusCode, raw.isEmpty ? 'HTTP ${res.statusCode}' : raw);
    }
    if (raw.trim().isEmpty) return null;
    return jsonDecode(raw);
  }

  void _handleWsFrame(Object? raw) {
    if (raw is! String) return;
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map) return;
    final m = decoded.cast<String, Object?>();
    final type = m['type'] as String? ?? '';
    final threadId = (m['sessionId'] as String?) ?? (m['threadId'] as String?) ?? '';
    final now = DateTime.now();

    switch (type) {
      case 'text_delta' || 'assistant.delta':
        _events.add(
          TextDeltaEvent(
            threadId: threadId,
            timestamp: now,
            itemId: (m['itemId'] as String?) ?? 'msg',
            delta: (m['delta'] as String?) ?? '',
          ),
        );
      case 'approval_required':
        final req = ApprovalRequest(
          requestId: (m['requestId'] as String?) ?? 'hermes-apr',
          threadId: threadId,
          engine: EngineKind.hermes,
          actionKind: (m['actionKind'] as String?) ?? 'tool',
          summary: (m['summary'] as String?) ?? 'Hermes tool approval',
          command: m['command'] as String?,
          targetPath: m['path'] as String?,
          risk: ApprovalRiskLevel.medium,
        );
        _events.add(ApprovalRequestedEvent(threadId: threadId, timestamp: now, request: req));
      case 'log':
        _events.add(
          LogStreamEvent(
            threadId: threadId,
            timestamp: now,
            entry: EngineLogEntry(
              timestamp: now,
              level: (m['level'] as String?) ?? 'info',
              source: (m['source'] as String?) ?? 'hermes',
              message: (m['message'] as String?) ?? '',
            ),
          ),
        );
      case 'turn_completed':
        _events.add(
          TurnCompletedEvent(
            threadId: threadId,
            timestamp: now,
            turnId: (m['turnId'] as String?) ?? '',
            status: (m['status'] as String?) ?? 'completed',
          ),
        );
    }
  }

  static List<Map<String, Object?>> _extractList(Object? json, String key) {
    if (json is List) {
      return [
        for (final e in json)
          if (e is Map) e.cast<String, Object?>(),
      ];
    }
    if (json is Map && json[key] is List) {
      return [
        for (final e in json[key] as List)
          if (e is Map) e.cast<String, Object?>(),
      ];
    }
    return const [];
  }

  static Map<String, Object?> _extractMap(Object? json, String key) {
    if (json is Map) {
      final m = json.cast<String, Object?>();
      if (m[key] is Map) return (m[key]! as Map).cast<String, Object?>();
      return m;
    }
    return const {};
  }

  static DateTime? _parseTime(Object? raw) {
    if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
    if (raw is String) return DateTime.tryParse(raw);
    return null;
  }

  static AgentThread _parseThread(Map<String, Object?> m) => AgentThread(
    id: (m['id'] as String?) ?? (m['sessionId'] as String?) ?? '',
    engine: EngineKind.hermes,
    title: (m['title'] as String?) ?? 'Hermes Session',
    cwd: m['cwd'] as String?,
    updatedAt: _parseTime(m['updatedAt']),
    running: m['running'] == true,
  );
}
