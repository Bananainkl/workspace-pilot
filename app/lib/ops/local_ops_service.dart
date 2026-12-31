import 'dart:convert';
import 'dart:io';

import 'package:workspace_pilot_agent_core/workspace_pilot_agent_core.dart';
import 'package:workspace_pilot_codex_client/workspace_pilot_codex_client.dart';

/// Pure-local filesystem & local-git Ops backend (Route A).
///
/// Gives Xiaomi Pad 8 Pro users the full Codex + Hermes workstation experience
/// (Memory, `agentskills.io` Skills, Git Worktrees, `/rollback` Checkpoints,
/// and `ExecPolicy` rules) 100% locally on disk with ZERO external servers required.
class LocalOpsService {
  LocalOpsService({required this.workspaceRoot});

  final String workspaceRoot;

  Directory get _workspacePilotDir => Directory(_join(workspaceRoot, '.workspace-pilot'));
  Directory get _memoryDir => Directory(_join(_workspacePilotDir.path, 'memory'));
  Directory get _skillsDir => Directory(_join(_workspacePilotDir.path, 'skills'));
  Directory get _checkpointsDir => Directory(_join(_workspacePilotDir.path, 'checkpoints'));
  File get _skillsStateFile => File(_join(_workspacePilotDir.path, 'skills-state.json'));
  File get _execPolicyFile => File(_join(_workspacePilotDir.path, 'execpolicy.json'));

  // ── 1. Local Hermes-style Curated Memory (MEMORY.md / USER.md) ──

  Future<List<MemoryDocument>> listMemoryDocuments() async {
    await _memoryDir.create(recursive: true);
    final defaults = <String, String>{
      'MEMORY.md': '# Workspace Pilot 本地项目记忆\n\n- 设备：Xiaomi Pad 8 Pro (3:2 3.2K)\n- 主力模型：中转站 ChatGPT + 图像生成\n',
      'USER.md': '# 用户偏好 (USER.md)\n\n- 交互语言：简体中文\n- 偏好：结论先行、纯本地优先\n',
    };
    for (final entry in defaults.entries) {
      final f = File(_join(_memoryDir.path, entry.key));
      if (!await f.exists()) {
        await f.writeAsString(entry.value);
      }
    }
    final docs = <MemoryDocument>[];
    await for (final entity in _memoryDir.list()) {
      if (entity is! File || !entity.path.endsWith('.md')) continue;
      final stat = await entity.stat();
      final name = _basename(entity.path);
      docs.add(
        MemoryDocument(
          name: name,
          path: entity.path,
          content: await entity.readAsString(),
          updatedAt: stat.modified,
        ),
      );
    }
    docs.sort((a, b) => a.name.compareTo(b.name));
    return docs;
  }

  Future<MemoryDocument> saveMemoryDocument({required String name, required String content}) async {
    final safeName = _sanitizeFileName(name, fallback: 'MEMORY.md');
    await _memoryDir.create(recursive: true);
    final file = File(_join(_memoryDir.path, safeName));
    await file.writeAsString(content);
    final stat = await file.stat();
    return MemoryDocument(name: safeName, path: file.path, content: content, updatedAt: stat.modified);
  }

  // ── 2. Local `agentskills.io` Skills Hub ──

  Future<Map<String, bool>> _readSkillStates() async {
    if (!await _skillsStateFile.exists()) return {};
    try {
      final raw = jsonDecode(await _skillsStateFile.readAsString());
      if (raw is Map) {
        return {
          for (final e in raw.entries)
            if (e.key is String && e.value is bool) e.key as String: e.value as bool,
        };
      }
    } catch (_) {}
    return {};
  }

  static const List<({String id, String name, String description})> kBundledFlagshipSkills = [
    (
      id: 'pure-code-video',
      name: 'pure-code-video',
      description: '开箱即用：本地纯代码全自动做视频（1080p60、timeline.json、内置卡片渲染与 5×5 质检）',
    ),
    (
      id: 'ai-image-prompt',
      name: 'ai-image-prompt',
      description: '开箱即用：自主写导演级提示词并调用已配置 ChatGPT 图像模型生成本地 PNG',
    ),
    (
      id: 'docx',
      name: 'docx',
      description: '开箱即用：Word 文档（.docx）零依赖生成/编辑/视觉质检（香港繁體 + PingFang HK）',
    ),
    (
      id: 'xlsx',
      name: 'xlsx',
      description: '开箱即用：Excel 电子表格（.xlsx）零依赖生成、实时公式与 LibreOffice 重算校验',
    ),
    (
      id: 'pptx',
      name: 'pptx',
      description: '开箱即用：PowerPoint 演示文稿（.pptx）16:9 高定多版式生成、配图嵌入与视觉验收',
    ),
  ];

  Future<List<SkillDescriptor>> listSkills() async {
    final states = await _readSkillStates();
    final found = <String, SkillDescriptor>{
      for (final builtIn in kBundledFlagshipSkills)
        builtIn.id: SkillDescriptor(
          id: builtIn.id,
          name: builtIn.name,
          description: builtIn.description,
          enabled: states[builtIn.id] ?? true,
          source: 'bundled',
        ),
    };
    final roots = [
      (_skillsDir, 'local-workspace-pilot'),
      (Directory(_join(workspaceRoot, '.agents/skills')), 'workspace'),
    ];
    for (final (dir, source) in roots) {
      if (!await dir.exists()) continue;
      await for (final sub in dir.list()) {
        if (sub is! Directory) continue;
        final skillFile = File(_join(sub.path, 'SKILL.md'));
        if (!await skillFile.exists()) continue;
        final id = _basename(sub.path);
        final raw = await skillFile.readAsString();
        final meta = _parseFrontmatter(raw);
        found[id] = SkillDescriptor(
          id: id,
          name: meta['name'] ?? id,
          description: meta['description'] ?? '本地技能（$source）',
          enabled: states[id] ?? true,
          source: source,
        );
      }
    }
    final list = found.values.toList()..sort((a, b) => a.name.compareTo(b.name));
    return list;
  }

  Future<void> setSkillEnabled(String skillId, bool enabled) async {
    await _workspacePilotDir.create(recursive: true);
    final states = await _readSkillStates();
    states[skillId] = enabled;
    await _skillsStateFile.writeAsString(const JsonEncoder.withIndent('  ').convert(states));
  }

  Future<SkillDescriptor> createLocalSkill({
    required String name,
    required String description,
    required String instructions,
  }) async {
    final slug = name
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fa5_-]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    final id = slug.isEmpty ? 'skill-${DateTime.now().millisecondsSinceEpoch}' : slug;
    final dir = Directory(_join(_skillsDir.path, id));
    await dir.create(recursive: true);
    final md = '---\nname: $name\ndescription: $description\n---\n\n$instructions\n';
    await File(_join(dir.path, 'SKILL.md')).writeAsString(md);
    return SkillDescriptor(
      id: id,
      name: name,
      description: description,
      enabled: true,
      source: 'local-workspace-pilot',
    );
  }

  // ── 3. Local File Checkpoints & `/rollback` Time Machine ──

  Future<CheckpointSnapshot> createCheckpoint({
    required String summary,
    List<String>? relativePaths,
  }) async {
    await _checkpointsDir.create(recursive: true);
    final now = DateTime.now();
    final id = 'cp-${now.millisecondsSinceEpoch}';
    final cpDir = Directory(_join(_checkpointsDir.path, id));
    await cpDir.create(recursive: true);

    final targets = relativePaths ?? await _discoverModifiedRelativePaths();
    final backedUp = <String>[];
    for (final rel in targets) {
      final safeRel = _safeRelativePath(rel);
      if (safeRel == null) continue;
      final src = File(_join(workspaceRoot, safeRel));
      if (!await src.exists()) continue;
      final dst = File(_join(_join(cpDir.path, 'files'), safeRel));
      await dst.parent.create(recursive: true);
      await src.copy(dst.path);
      backedUp.add(safeRel);
    }
    final manifest = {
      'id': id,
      'createdAt': now.toIso8601String(),
      'summary': summary.trim().isEmpty ? '本地文件快照' : summary.trim(),
      'changedFiles': backedUp,
    };
    await File(_join(cpDir.path, 'manifest.json')).writeAsString(const JsonEncoder.withIndent('  ').convert(manifest));
    return CheckpointSnapshot(
      id: id,
      createdAt: now,
      summary: manifest['summary']! as String,
      changedFiles: List.unmodifiable(backedUp),
    );
  }

  Future<List<CheckpointSnapshot>> listCheckpoints() async {
    if (!await _checkpointsDir.exists()) return const [];
    final out = <CheckpointSnapshot>[];
    await for (final entry in _checkpointsDir.list()) {
      if (entry is! Directory) continue;
      final manifestFile = File(_join(entry.path, 'manifest.json'));
      if (!await manifestFile.exists()) continue;
      try {
        final m = (jsonDecode(await manifestFile.readAsString()) as Map).cast<String, Object?>();
        out.add(
          CheckpointSnapshot(
            id: (m['id'] as String?) ?? _basename(entry.path),
            createdAt: DateTime.tryParse((m['createdAt'] as String?) ?? '') ?? DateTime.now(),
            summary: (m['summary'] as String?) ?? '',
            changedFiles: [
              if (m['changedFiles'] is List)
                for (final f in m['changedFiles'] as List)
                  if (f is String) f,
            ],
          ),
        );
      } catch (_) {}
    }
    out.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return out;
  }

  Future<int> rollbackCheckpoint(String checkpointId) async {
    final safeId = _sanitizeFileName(checkpointId, fallback: '');
    if (safeId.isEmpty) return 0;
    final cpDir = Directory(_join(_checkpointsDir.path, safeId));
    final manifestFile = File(_join(cpDir.path, 'manifest.json'));
    if (!await manifestFile.exists()) return 0;
    final m = (jsonDecode(await manifestFile.readAsString()) as Map).cast<String, Object?>();
    final files = (m['changedFiles'] is List) ? (m['changedFiles'] as List).whereType<String>() : const <String>[];
    var restored = 0;
    for (final rel in files) {
      final safeRel = _safeRelativePath(rel);
      if (safeRel == null) continue;
      final backup = File(_join(_join(cpDir.path, 'files'), safeRel));
      if (!await backup.exists()) continue;
      final target = File(_join(workspaceRoot, safeRel));
      await target.parent.create(recursive: true);
      await backup.copy(target.path);
      restored++;
    }
    return restored;
  }

  // ── 4. Local Git Worktrees (Codex-style Branch Isolation) ──

  Future<List<WorktreeInfo>> listWorktrees() async {
    try {
      final res = await Process.run('git', ['worktree', 'list', '--porcelain'], workingDirectory: workspaceRoot);
      if (res.exitCode != 0) return const [];
      return parseGitWorktreePorcelain(res.stdout.toString());
    } catch (_) {
      return const [];
    }
  }

  Future<WorktreeInfo?> createWorktree({required String branch, String? baseRef}) async {
    final safeSlug = branch.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-');
    final wtDir = _join(_join(_workspacePilotDir.path, 'worktrees'), safeSlug);
    await Directory(_join(_workspacePilotDir.path, 'worktrees')).create(recursive: true);
    final args = ['worktree', 'add', '-b', branch, wtDir, if (baseRef != null && baseRef.isNotEmpty) baseRef];
    final res = await Process.run('git', args, workingDirectory: workspaceRoot);
    if (res.exitCode != 0) {
      throw ProcessException('git', args, res.stderr.toString(), res.exitCode);
    }
    return WorktreeInfo(path: wtDir, branch: branch);
  }

  Future<void> removeWorktree(String path) async {
    await Process.run('git', ['worktree', 'remove', path], workingDirectory: workspaceRoot);
  }

  // ── 5. Local ExecPolicy Rule Persistence ──

  Future<List<ExecPolicyRule>> loadExecPolicyRules() async {
    if (!await _execPolicyFile.exists()) return ExecPolicyEvaluator.defaultRules;
    try {
      final raw = jsonDecode(await _execPolicyFile.readAsString());
      if (raw is! List) return ExecPolicyEvaluator.defaultRules;
      return [
        for (final item in raw)
          if (item is Map && item['prefix'] is String)
            ExecPolicyRule(
              prefix: item['prefix'] as String,
              verdict: switch (item['verdict']) {
                'allow' => ExecPolicyVerdict.allow,
                'deny' => ExecPolicyVerdict.deny,
                _ => ExecPolicyVerdict.prompt,
              },
              note: item['note'] as String?,
            ),
      ];
    } catch (_) {
      return ExecPolicyEvaluator.defaultRules;
    }
  }

  Future<void> saveExecPolicyRules(List<ExecPolicyRule> rules) async {
    await _workspacePilotDir.create(recursive: true);
    final payload = [
      for (final r in rules)
        {'prefix': r.prefix, 'verdict': r.verdict.name, if (r.note != null) 'note': r.note},
    ];
    await _execPolicyFile.writeAsString(const JsonEncoder.withIndent('  ').convert(payload));
  }

  // ── Helpers ──

  Future<List<String>> _discoverModifiedRelativePaths() async {
    try {
      final res = await Process.run('git', ['status', '--porcelain'], workingDirectory: workspaceRoot);
      if (res.exitCode == 0) {
        final paths = <String>[];
        for (final line in res.stdout.toString().split('\n')) {
          if (line.length < 4) continue;
          final rawPath = line.substring(3).trim();
          if (rawPath.isNotEmpty && !rawPath.startsWith('.workspace-pilot/')) {
            paths.add(rawPath);
          }
        }
        if (paths.isNotEmpty) return paths;
      }
    } catch (_) {}
    // Fallback for non-git workspaces: snapshot memory docs.
    return const ['.workspace-pilot/memory/MEMORY.md', '.workspace-pilot/memory/USER.md'];
  }

  static List<WorktreeInfo> parseGitWorktreePorcelain(String stdout) {
    final list = <WorktreeInfo>[];
    String? path;
    String? head;
    String branch = 'detached';
    var bare = false;

    void flush() {
      if (path == null || path!.isEmpty) return;
      list.add(
        WorktreeInfo(
          path: path!,
          branch: branch,
          headCommit: head,
          isMain: list.isEmpty,
          isBare: bare,
        ),
      );
      path = null;
      head = null;
      branch = 'detached';
      bare = false;
    }

    for (final raw in stdout.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) {
        flush();
      } else if (line.startsWith('worktree ')) {
        path = line.substring('worktree '.length).trim();
      } else if (line.startsWith('HEAD ')) {
        head = line.substring('HEAD '.length).trim();
      } else if (line.startsWith('branch ')) {
        branch = line.substring('branch '.length).replaceFirst('refs/heads/', '').trim();
      } else if (line == 'bare') {
        bare = true;
      }
    }
    flush();
    return list;
  }

  static Map<String, String> _parseFrontmatter(String content) {
    final result = <String, String>{};
    if (!content.startsWith('---')) return result;
    final end = content.indexOf('\n---', 3);
    if (end < 0) return result;
    final header = content.substring(3, end);
    for (final line in header.split('\n')) {
      final idx = line.indexOf(':');
      if (idx <= 0) continue;
      final k = line.substring(0, idx).trim();
      final v = line.substring(idx + 1).trim();
      if (k.isNotEmpty && v.isNotEmpty) result[k] = v;
    }
    return result;
  }

  static String? _safeRelativePath(String raw) {
    final normalized = raw.replaceAll('\\', '/').trim();
    if (normalized.isEmpty || normalized.startsWith('/') || normalized.contains('..')) return null;
    return normalized;
  }

  static String _sanitizeFileName(String raw, {required String fallback}) {
    final cleaned = raw.replaceAll(RegExp(r'[/\\:*?"<>|\r\n]'), '_').replaceAll('..', '_').trim();
    return cleaned.isEmpty ? fallback : cleaned;
  }

  static String _join(String a, String b) {
    final left = a.endsWith('/') ? a.substring(0, a.length - 1) : a;
    final right = b.startsWith('/') ? b.substring(1) : b;
    return '$left/$right';
  }

  static String _basename(String path) {
    final trimmed = path.endsWith('/') ? path.substring(0, path.length - 1) : path;
    final idx = trimmed.lastIndexOf('/');
    return idx < 0 ? trimmed : trimmed.substring(idx + 1);
  }
}
