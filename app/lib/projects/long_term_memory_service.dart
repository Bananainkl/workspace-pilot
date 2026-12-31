import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../share_code/guest_fs.dart';
import 'project_workspace_service.dart';

class LongTermMemoryState {
  const LongTermMemoryState({
    required this.content,
    required this.autoRetrospectEnabled,
    required this.substantiveTurnCount,
    this.lastRetrospectionAt,
    required this.memoryPath,
  });

  final String content;
  final bool autoRetrospectEnabled;
  final int substantiveTurnCount;
  final DateTime? lastRetrospectionAt;
  final String memoryPath;
}

/// Manages on-device global long-term user memory (`$DSH_HOME/memory/LONG_TERM_MEMORY.md`)
/// with secret redaction, automatic retrospection settings, and manual synthesis across
/// active local projects and session ledgers.
class LongTermMemoryService {
  const LongTermMemoryService();

  static const shared = LongTermMemoryService();
  static const defaultTemplate =
      '# 用户长期记忆与工作偏好\n\n'
      '## 1. 输出与语言偏好\n'
      '- 正式对外交付文档（Word / Excel / PPT / 报告）默认采用香港繁體（PingFang HK）。\n'
      '- 制作 PPT 默认图文并茂：先调用 generate_image 生成配图至 assets/，默认选用 illustrated_atlas 主题。\n\n'
      '## 2. 常用工作流与领域重点\n'
      '- （系统会每 8 次深度对话及每周定期自动复盘沉淀至此）\n\n'
      '## 3. 近期项目总结与经验教训\n'
      '- （暂无自动复盘条目）\n';

  static final List<RegExp> _secretPatterns = [
    RegExp(r'sk-[A-Za-z0-9_-]{16,}'),
    RegExp(r'gh[pousr]_[A-Za-z0-9_]{20,}'),
    RegExp(r'github_pat_[A-Za-z0-9_]{20,}'),
    RegExp(r'AIza[0-9A-Za-z_-]{20,}'),
    RegExp(r'AKIA[0-9A-Z]{16}'),
    RegExp(r'xox[baprs]-[A-Za-z0-9-]{16,}'),
    RegExp(r'eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9._-]{10,}'),
    RegExp(r'Bearer\s+[A-Za-z0-9._-]{16,}', caseSensitive: false),
    RegExp(r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|$)'),
    RegExp(r'(api[_-]?key|password|secret|access[_-]?token|auth[_-]?token)\s*[:=]\s*["\x27]?[^\s"\x27,;]{8,}', caseSensitive: false),
  ];

  static String redactSecrets(String raw) {
    var cleaned = raw;
    for (final re in _secretPatterns) {
      cleaned = cleaned.replaceAll(re, '[REDACTED]');
    }
    return cleaned;
  }

  /// Preserves the top title and Sections 1–2 (plus Section 3 heading) while dropping
  /// the oldest `### ` retrospection snapshot blocks when exceeding [maxChars].
  static String trimLongTermMemory(String md, {int maxChars = 8000}) {
    if (md.length <= maxChars) return md;
    final firstSnapshotIdx = md.indexOf('\n### ');
    if (firstSnapshotIdx < 0) {
      final keep = (maxChars - 32).clamp(1, md.length);
      return '…(已裁剪较早内容)\n${md.substring(md.length - keep)}';
    }
    final prefix = md.substring(0, firstSnapshotIdx).trimEnd();
    if (prefix.length >= maxChars) {
      return prefix.substring(0, maxChars);
    }
    final rest = md.substring(firstSnapshotIdx + 1);
    final rawBlocks = rest.split(RegExp(r'\n(?=### )'));
    final kept = <String>[];
    var totalLen = prefix.length;
    for (var i = rawBlocks.length - 1; i >= 0; i--) {
      final block = rawBlocks[i].trim();
      if (block.isEmpty) continue;
      final needed = 2 + block.length + 1;
      if (totalLen + needed <= maxChars) {
        kept.add(block);
        totalLen += needed;
      } else {
        if (kept.isEmpty) {
          final avail = maxChars - prefix.length - 3;
          if (avail > 20) kept.add(block.substring(0, avail));
        }
        break;
      }
    }
    if (kept.isEmpty) return '$prefix\n';
    return '$prefix\n\n${kept.reversed.join('\n\n')}\n';
  }

  Future<Directory> resolveMemoryDir({Directory? overrideDir}) async {
    if (overrideDir != null) {
      if (!overrideDir.existsSync()) overrideDir.createSync(recursive: true);
      return overrideDir;
    }
    final guestFs = await GuestFs.local();
    if (guestFs != null) {
      final dir = guestFs.dir('/root/.dsh/memory');
      try {
        if (!dir.existsSync()) dir.createSync(recursive: true);
        return dir;
      } catch (_) {}
    }
    final sup = await getApplicationSupportDirectory();
    final fallback = Directory(p.join(sup.path, 'memory'));
    if (!fallback.existsSync()) fallback.createSync(recursive: true);
    return fallback;
  }

  Future<LongTermMemoryState> load({Directory? overrideDir}) async {
    final dir = await resolveMemoryDir(overrideDir: overrideDir);
    final memFile = File(p.join(dir.path, 'LONG_TERM_MEMORY.md'));
    final metaFile = File(p.join(dir.path, 'retrospection-meta.json'));
    if (!memFile.existsSync()) {
      _atomicWrite(memFile, defaultTemplate);
    }
    final content = memFile.readAsStringSync();
    var autoEnabled = true;
    var count = 0;
    DateTime? lastAt;
    if (metaFile.existsSync()) {
      try {
        final raw = jsonDecode(metaFile.readAsStringSync());
        if (raw is Map) {
          if (raw['autoRetrospectEnabled'] is bool) autoEnabled = raw['autoRetrospectEnabled'] as bool;
          if (raw['substantiveTurnCount'] is int) count = raw['substantiveTurnCount'] as int;
          if (raw['lastRetrospectionAt'] is String) {
            lastAt = DateTime.tryParse(raw['lastRetrospectionAt'] as String);
          }
        }
      } catch (_) {}
    }
    return LongTermMemoryState(
      content: content,
      autoRetrospectEnabled: autoEnabled,
      substantiveTurnCount: count,
      lastRetrospectionAt: lastAt,
      memoryPath: memFile.path,
    );
  }

  Future<void> saveContent(String content, {Directory? overrideDir}) async {
    final dir = await resolveMemoryDir(overrideDir: overrideDir);
    final memFile = File(p.join(dir.path, 'LONG_TERM_MEMORY.md'));
    _atomicWrite(memFile, '${trimLongTermMemory(redactSecrets(content)).trimEnd()}\n');
  }

  Future<void> setAutoRetrospect(bool enabled, {Directory? overrideDir}) async {
    final dir = await resolveMemoryDir(overrideDir: overrideDir);
    final metaFile = File(p.join(dir.path, 'retrospection-meta.json'));
    final cur = _readMetaMap(metaFile);
    cur['autoRetrospectEnabled'] = enabled;
    _atomicWrite(metaFile, const JsonEncoder.withIndent('  ').convert(cur));
  }

  /// Synthesizes an immediate local retrospection digest from existing local project
  /// `MEMORY.md` / `.workspace-pilot/HANDOFF.md` snapshots and appends a dated entry safely.
  Future<LongTermMemoryState> runLocalRetrospection({
    Directory? overrideDir,
    Directory? overrideProjectsRoot,
  }) async {
    final dir = await resolveMemoryDir(overrideDir: overrideDir);
    final state = await load(overrideDir: dir);
    final projects = await ProjectWorkspaceService.shared.listProjects(overrideRoot: overrideProjectsRoot);

    final bulletLines = <String>[];
    for (final proj in projects.take(6)) {
      final snap = await ProjectWorkspaceService.shared.loadSnapshot(proj.hostPath);
      if (snap == null) continue;
      final summaryLine = _extractFirstSubstantiveLine(snap.handoffMd) ?? _extractFirstSubstantiveLine(snap.memoryMd);
      if (summaryLine != null) {
        bulletLines.add('- 项目「${snap.label}」：$summaryLine');
      }
    }

    final now = DateTime.now();
    final stamp =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} '
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    final sectionBody = bulletLines.isEmpty
        ? '- 复盘时间：$stamp — 当前暂未发现新的跨项目交接摘要；将继续随日常对话每 8 轮自动沉淀。'
        : '- 复盘时间：$stamp（扫描 ${projects.length} 个本地项目）\n${bulletLines.join('\n')}';

    final cleanCurrent = state.content.replaceAll('- （暂无自动复盘条目）\n', '').trimEnd();
    final updated = redactSecrets('$cleanCurrent\n\n### 复盘快照 ($stamp)\n$sectionBody\n');
    final capped = trimLongTermMemory(updated);

    _atomicWrite(File(p.join(dir.path, 'LONG_TERM_MEMORY.md')), capped);
    final metaFile = File(p.join(dir.path, 'retrospection-meta.json'));
    final meta = _readMetaMap(metaFile);
    meta['lastRetrospectionAt'] = now.toIso8601String();
    meta['substantiveTurnCount'] = 0;
    meta['autoRetrospectEnabled'] = state.autoRetrospectEnabled;
    _atomicWrite(metaFile, const JsonEncoder.withIndent('  ').convert(meta));

    return load(overrideDir: dir);
  }

  String? _extractFirstSubstantiveLine(String md) {
    for (final raw in md.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      if (line.contains('待记录') || line.contains('暂无')) continue;
      final stripped = line.replaceFirst(RegExp(r'^-\s*'), '').trim();
      if (stripped.length >= 4) {
        return stripped.length > 100 ? '${stripped.substring(0, 100)}…' : stripped;
      }
    }
    return null;
  }

  Map<String, dynamic> _readMetaMap(File file) {
    if (!file.existsSync()) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  void _atomicWrite(File target, String content) {
    target.parent.createSync(recursive: true);
    final tmp = File('${target.path}.tmp-${DateTime.now().microsecondsSinceEpoch}');
    tmp.writeAsStringSync(content, flush: true);
    try {
      tmp.renameSync(target.path);
    } catch (_) {
      target.writeAsStringSync(content, flush: true);
      if (tmp.existsSync()) {
        try {
          tmp.deleteSync();
        } catch (_) {}
      }
    }
  }
}

extension _TrimEndExt on String {
  String trimEnd() => replaceFirst(RegExp(r'\s+$'), '');
}
