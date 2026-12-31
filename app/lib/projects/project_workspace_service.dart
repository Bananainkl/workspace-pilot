import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../runtime/local_paths.dart';
import '../share_code/guest_fs.dart';

class LocalProjectInfo {
  const LocalProjectInfo({
    required this.name,
    required this.hostPath,
    required this.guestPath,
    required this.fileCount,
    required this.updatedAt,
    this.displayName,
    this.hasMemory = false,
    this.hasHandoff = false,
    this.hasLedger = false,
  });

  final String name;
  final String? displayName;
  final String hostPath;
  final String guestPath;
  final int fileCount;
  final DateTime updatedAt;
  final bool hasMemory;
  final bool hasHandoff;
  final bool hasLedger;

  String get label => (displayName?.trim().isNotEmpty ?? false) ? displayName!.trim() : name;
}

class ProjectMemorySnapshot {
  const ProjectMemorySnapshot({
    required this.projectName,
    required this.hostPath,
    required this.memoryMd,
    required this.handoffMd,
    required this.ledgerMd,
    required this.files,
    this.displayName,
  });

  final String projectName;
  final String? displayName;
  final String hostPath;
  final String memoryMd;
  final String handoffMd;
  final String ledgerMd;
  final List<({String relativePath, int bytes, bool isDir})> files;

  String get label => (displayName?.trim().isNotEmpty ?? false) ? displayName!.trim() : projectName;
}

/// Manages Codex-style local project folders for Workspace Pilot Android Phone & Tablet.
///
/// Prefers `/sdcard/Download/Workspace Pilot/Projects` when external storage is writable
/// (so files are immediately visible in Android's system Files app), and falls
/// back transparently to `$DSH_HOME/../workspace/projects` or app support.
class ProjectWorkspaceService {
  const ProjectWorkspaceService();

  static const shared = ProjectWorkspaceService();
  static const externalProjectsRoot = '/sdcard/Download/Workspace Pilot/Projects';
  static const rootMemoryRelPath = 'MEMORY.md';
  static const memoryRelPath = '.workspace-pilot/PROJECT_MEMORY.md';
  static const handoffRelPath = '.workspace-pilot/HANDOFF.md';
  static const ledgerRelPath = '.workspace-pilot/TASK_LEDGER.md';
  static const projectMetaRelPath = '.workspace-pilot/project.json';

  Future<({Directory dir, String guestPath})> resolveProjectsRoot() async {
    if (Platform.isAndroid) {
      final ext = Directory(externalProjectsRoot);
      try {
        if (!ext.existsSync()) ext.createSync(recursive: true);
        final probe = File('${ext.path}/.probe-${DateTime.now().microsecondsSinceEpoch}');
        probe.writeAsStringSync('ok');
        probe.deleteSync();
        return (dir: ext, guestPath: externalProjectsRoot);
      } catch (_) {
        // External storage permission not granted yet; fall back cleanly.
      }
    }
    final guestFs = await GuestFs.local();
    if (guestFs != null) {
      final ws = guestFs.dir('/root/workspace/projects');
      try {
        if (!ws.existsSync()) ws.createSync(recursive: true);
        return (
          dir: ws,
          guestPath: LocalPaths.noGuest ? ws.path : '/root/workspace/projects',
        );
      } catch (_) {}
    }
    final sup = await getApplicationSupportDirectory();
    final fallback = Directory('${sup.path}/projects');
    if (!fallback.existsSync()) fallback.createSync(recursive: true);
    return (dir: fallback, guestPath: fallback.path);
  }

  String sanitizeProjectSlug(String rawName) {
    final trimmed = rawName.trim();
    final cleaned = trimmed
        .replaceAll(RegExp(r'[\\/:*?"<>|]+'), '-')
        .replaceAll(RegExp(r'\s+'), '-')
        .replaceAll(RegExp(r'-{2,}'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..' || cleaned.startsWith('.')) {
      final now = DateTime.now();
      return 'project-${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}-${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
    }
    return cleaned.length > 60 ? cleaned.substring(0, 60) : cleaned;
  }

  Future<LocalProjectInfo> createProject({
    required String name,
    String? goal,
    Directory? overrideRoot,
    String? overrideGuestRoot,
  }) async {
    final root = overrideRoot != null
        ? (dir: overrideRoot, guestPath: overrideGuestRoot ?? overrideRoot.path)
        : await resolveProjectsRoot();
    final slug = sanitizeProjectSlug(name);
    final dir = Directory(p.join(root.dir.path, slug));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final displayName = name.trim().isEmpty ? slug : name.trim();
    _ensureProjectScaffold(dir, slug: slug, displayName: displayName, goal: goal);

    final stat = dir.statSync();
    return LocalProjectInfo(
      name: slug,
      displayName: displayName,
      hostPath: dir.path,
      guestPath: '${root.guestPath}/$slug',
      fileCount: _countNonHiddenFiles(dir),
      updatedAt: stat.modified,
      hasMemory: File(p.join(dir.path, rootMemoryRelPath)).existsSync() ||
          File(p.join(dir.path, memoryRelPath)).existsSync(),
      hasHandoff: File(p.join(dir.path, handoffRelPath)).existsSync(),
      hasLedger: File(p.join(dir.path, ledgerRelPath)).existsSync(),
    );
  }

  void _ensureProjectScaffold(Directory dir, {required String slug, required String displayName, String? goal}) {
    Directory(p.join(dir.path, 'inputs')).createSync(recursive: true);
    Directory(p.join(dir.path, 'assets')).createSync(recursive: true);
    Directory(p.join(dir.path, 'outputs')).createSync(recursive: true);
    Directory(p.join(dir.path, '.workspace-pilot')).createSync(recursive: true);

    final nowIso = DateTime.now().toIso8601String();
    final metaFile = File(p.join(dir.path, projectMetaRelPath));
    final explicitGoal = (goal?.trim().isNotEmpty ?? false) ? goal!.trim() : null;
    final goalLine = explicitGoal ?? '（请在此明确本项目的最终目标）';
    if (!metaFile.existsSync()) {
      _atomicWrite(
        metaFile,
        const JsonEncoder.withIndent('  ').convert({
          'slug': slug,
          'displayName': displayName,
          'goal': goalLine,
          'createdAt': nowIso,
          'updatedAt': nowIso,
        }),
      );
    } else if (explicitGoal != null || (displayName.isNotEmpty && displayName != slug)) {
      Map<String, dynamic> existing = <String, dynamic>{};
      try {
        final decoded = jsonDecode(metaFile.readAsStringSync());
        if (decoded is Map) existing = Map<String, dynamic>.from(decoded);
      } catch (_) {}
      existing['slug'] = existing['slug'] ?? slug;
      if (displayName.isNotEmpty && displayName != slug) existing['displayName'] = displayName;
      if (explicitGoal != null) existing['goal'] = explicitGoal;
      existing['createdAt'] = existing['createdAt'] ?? nowIso;
      existing['updatedAt'] = nowIso;
      _atomicWrite(metaFile, const JsonEncoder.withIndent('  ').convert(existing));
    }

    final rootMemFile = File(p.join(dir.path, rootMemoryRelPath));
    final legacyMemFile = File(p.join(dir.path, memoryRelPath));
    final defaultMemoryTemplate =
        '# 项目记忆：$displayName\n\n'
        '## 1. 核心目标\n$goalLine\n\n'
        '## 2. 当前状态（自动交接）\n'
        '- 项目已初始化（$nowIso），已自动启用跨对话记忆共享与收尾交接机制。\n\n'
        '## 3. 已确认事实与关键数字（后续步骤必须严格一致）\n'
        '- （待记录）\n\n'
        '## 4. 输出规范与约束\n'
        '- 正式交付文档统一采用香港繁體（PingFang HK）\n'
        '- 制作 PPT 时须先调用 generate_image 生成配图至 assets/，严禁纯文字灰框页\n'
        '- 产出文件统一保存至 outputs/ 目录\n';
    if (!rootMemFile.existsSync()) {
      final seed = legacyMemFile.existsSync() ? legacyMemFile.readAsStringSync() : defaultMemoryTemplate;
      _atomicWrite(rootMemFile, seed);
    } else if (explicitGoal != null) {
      final cur = rootMemFile.readAsStringSync();
      final updated = cur.replaceFirst(
        RegExp(r'(## 1\. 核心目标\r?\n)([\s\S]*?)(?=\r?\n## |$)'),
        '## 1. 核心目标\n$explicitGoal\n',
      );
      if (updated != cur) _atomicWrite(rootMemFile, updated);
    }
    if (!legacyMemFile.existsSync()) {
      _atomicWrite(legacyMemFile, rootMemFile.readAsStringSync());
    } else if (explicitGoal != null) {
      final cur = legacyMemFile.readAsStringSync();
      final updated = cur.replaceFirst(
        RegExp(r'(## 1\. 核心目标\r?\n)([\s\S]*?)(?=\r?\n## |$)'),
        '## 1. 核心目标\n$explicitGoal\n',
      );
      if (updated != cur) _atomicWrite(legacyMemFile, updated);
    }

    final handoffFile = File(p.join(dir.path, handoffRelPath));
    if (!handoffFile.existsSync()) {
      _atomicWrite(
        handoffFile,
        '# 跨对话自动交接：$displayName\n\n'
        '- 最近更新时间：$nowIso\n'
        '- 当前阶段：已初始化\n\n'
        '## 最新完成工作\n'
        '- 已自动创建标准项目结构（inputs/、assets/、outputs/、MEMORY.md、.workspace-pilot/HANDOFF.md、.workspace-pilot/TASK_LEDGER.md）。\n\n'
        '## 产出与变动文件\n'
        '- （暂无）\n\n'
        '## 下一步待办\n'
        '- 放入待分析文件至 inputs/，或直接开始对话；每轮工作结束后系统会自动更新本交接文档。\n',
      );
    }

    final ledgerFile = File(p.join(dir.path, ledgerRelPath));
    if (!ledgerFile.existsSync()) {
      _atomicWrite(
        ledgerFile,
        '# 任务进度与文件账本：$displayName\n\n'
        '## 步骤清单\n'
        '- [ ] 明确目标并检查 inputs/ 输入文件\n\n'
        '## 关键文件索引\n'
        '- MEMORY.md（跨对话项目总记忆）\n'
        '- .workspace-pilot/HANDOFF.md（每轮自动更新的跨对话交接）\n'
        '- inputs/（待分析的本地文件）\n'
        '- assets/（AI 生成的配图与视觉资产）\n'
        '- outputs/（存放最终产出文件）\n',
      );
    }
  }

  String? _readDisplayName(Directory dir) {
    final metaFile = File(p.join(dir.path, projectMetaRelPath));
    if (!metaFile.existsSync()) return null;
    try {
      final map = jsonDecode(metaFile.readAsStringSync());
      if (map is Map && map['displayName'] is String) {
        final s = (map['displayName'] as String).trim();
        if (s.isNotEmpty) return s;
      }
    } catch (_) {}
    return null;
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

  Future<List<LocalProjectInfo>> listProjects({
    Directory? overrideRoot,
    String? overrideGuestRoot,
  }) async {
    final root = overrideRoot != null
        ? (dir: overrideRoot, guestPath: overrideGuestRoot ?? overrideRoot.path)
        : await resolveProjectsRoot();
    if (!root.dir.existsSync()) return const [];
    final out = <LocalProjectInfo>[];
    for (final entity in root.dir.listSync()) {
      if (entity is! Directory) continue;
      final name = _basename(entity.path);
      if (name.startsWith('.')) continue;
      final stat = entity.statSync();
      out.add(
        LocalProjectInfo(
          name: name,
          displayName: _readDisplayName(entity),
          hostPath: entity.path,
          guestPath: '${root.guestPath}/$name',
          fileCount: _countNonHiddenFiles(entity),
          updatedAt: stat.modified,
          hasMemory: File(p.join(entity.path, rootMemoryRelPath)).existsSync() ||
              File(p.join(entity.path, memoryRelPath)).existsSync(),
          hasHandoff: File(p.join(entity.path, handoffRelPath)).existsSync(),
          hasLedger: File(p.join(entity.path, ledgerRelPath)).existsSync(),
        ),
      );
    }
    out.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return out;
  }

  Future<List<String>> importFilesIntoProject({
    required String projectHostPath,
    required List<File> sourceFiles,
  }) async {
    final inputsDir = _resolveProjectSubdirectory(projectHostPath, 'inputs', create: true);
    final importedRelPaths = <String>[];
    for (final src in sourceFiles) {
      if (!src.existsSync()) continue;
      final name = _basename(src.path);
      final destinationName = _uniqueFileName(inputsDir, name);
      final dest = File(p.join(inputsDir.path, destinationName));
      await src.copy(dest.path);
      importedRelPaths.add('inputs/$destinationName');
    }
    return importedRelPaths;
  }

  Future<String?> resolveHostPathFromGuest(String? guestPath) async {
    if (guestPath == null || guestPath.trim().isEmpty) return null;
    final p = guestPath.trim();
    if (p.startsWith('/sdcard/') || Directory(p).existsSync()) return p;
    final guestFs = await GuestFs.local();
    if (guestFs != null) {
      final host = guestFs.dir(p);
      if (host.existsSync()) return host.path;
    }
    return null;
  }

  Future<ProjectMemorySnapshot?> loadSnapshot(String projectHostPath) async {
    final dir = Directory(projectHostPath);
    if (!dir.existsSync()) return null;
    final projectDir = Directory(dir.resolveSymbolicLinksSync());
    final slug = _basename(projectDir.path);
    final displayName = _readDisplayName(projectDir);
    _ensureProjectScaffold(projectDir, slug: slug, displayName: displayName ?? slug);
    final metadataDir = _resolveProjectSubdirectory(projectDir.path, '.workspace-pilot', create: false);
    final rootMemFile = File(p.join(projectDir.path, rootMemoryRelPath));
    final memFile = File(p.join(metadataDir.path, 'PROJECT_MEMORY.md'));
    final handoffFile = File(p.join(metadataDir.path, 'HANDOFF.md'));
    final ledgerFile = File(p.join(metadataDir.path, 'TASK_LEDGER.md'));
    final mem = rootMemFile.existsSync()
        ? rootMemFile.readAsStringSync()
        : (memFile.existsSync() ? memFile.readAsStringSync() : '');
    final handoff = handoffFile.existsSync() ? handoffFile.readAsStringSync() : '';
    final ledger = ledgerFile.existsSync() ? ledgerFile.readAsStringSync() : '';
    final files = <({String relativePath, int bytes, bool isDir})>[];
    void walk(Directory cur, int depth) {
      if (depth > 2 || files.length >= 80) return;
      List<FileSystemEntity> entries;
      try {
        entries = cur.listSync()..sort((a, b) => a.path.compareTo(b.path));
      } catch (_) {
        return;
      }
      for (final e in entries) {
        if (files.length >= 80) break;
        final base = _basename(e.path);
        if (base == '.git' || base == 'node_modules' || base == '.DS_Store') continue;
        final rel = p.relative(e.path, from: projectDir.path);
        if (e is Directory) {
          files.add((relativePath: '$rel/', bytes: 0, isDir: true));
          if (base != '.workspace-pilot') walk(e, depth + 1);
        } else if (e is File) {
          files.add((relativePath: rel, bytes: e.lengthSync(), isDir: false));
        }
      }
    }

    walk(projectDir, 0);
    return ProjectMemorySnapshot(
      projectName: slug,
      displayName: displayName,
      hostPath: projectDir.path,
      memoryMd: mem,
      handoffMd: handoff,
      ledgerMd: ledger,
      files: files,
    );
  }

  Future<void> saveMemory({required String projectHostPath, required String content}) async {
    final projectDir = Directory(projectHostPath);
    if (!projectDir.existsSync()) {
      throw FileSystemException('Project directory does not exist', projectHostPath);
    }
    final rootPath = p.normalize(projectDir.resolveSymbolicLinksSync());
    final metadataDir = _resolveProjectSubdirectory(rootPath, '.workspace-pilot', create: true);
    _atomicWrite(File(p.join(rootPath, rootMemoryRelPath)), content);
    _atomicWrite(File(p.join(metadataDir.path, 'PROJECT_MEMORY.md')), content);
  }

  Future<void> saveHandoff({required String projectHostPath, required String content}) async {
    final metadataDir = _resolveProjectSubdirectory(projectHostPath, '.workspace-pilot', create: true);
    _atomicWrite(File(p.join(metadataDir.path, 'HANDOFF.md')), content);
  }

  Future<void> saveLedger({required String projectHostPath, required String content}) async {
    final metadataDir = _resolveProjectSubdirectory(projectHostPath, '.workspace-pilot', create: true);
    _atomicWrite(File(p.join(metadataDir.path, 'TASK_LEDGER.md')), content);
  }

  Directory _resolveProjectSubdirectory(String projectHostPath, String name, {required bool create}) {
    final projectDir = Directory(projectHostPath);
    if (!projectDir.existsSync()) {
      throw FileSystemException('Project directory does not exist', projectHostPath);
    }
    final rootPath = p.normalize(projectDir.resolveSymbolicLinksSync());
    final child = Directory(p.join(rootPath, name));
    if (!child.existsSync()) {
      if (!create) return child;
      child.createSync();
    }
    final childPath = p.normalize(child.resolveSymbolicLinksSync());
    if (!p.isWithin(rootPath, childPath)) {
      throw FileSystemException('Project metadata path escapes the selected folder', child.path);
    }
    return Directory(childPath);
  }

  String _uniqueFileName(Directory directory, String name) {
    if (!File(p.join(directory.path, name)).existsSync()) return name;
    final extension = p.extension(name);
    final stem = extension.isEmpty ? name : name.substring(0, name.length - extension.length);
    var suffix = 2;
    while (File(p.join(directory.path, '$stem ($suffix)$extension')).existsSync()) {
      suffix++;
    }
    return '$stem ($suffix)$extension';
  }

  int _countNonHiddenFiles(Directory dir) {
    var count = 0;
    try {
      final root = dir.resolveSymbolicLinksSync();
      for (final e in dir.listSync(recursive: true)) {
        if (e is! File) continue;
        final rel = p.relative(e.path, from: root);
        if (rel.startsWith('.') || rel.contains('/.')) continue;
        count++;
      }
    } catch (_) {}
    return count;
  }

  String _basename(String path) {
    final parts = path.split(RegExp(r'[/\\]')).where((p) => p.isNotEmpty).toList();
    return parts.isEmpty ? path : parts.last;
  }
}
