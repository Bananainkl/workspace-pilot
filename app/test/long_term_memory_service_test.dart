import 'dart:io';

import 'package:workspace_pilot/projects/long_term_memory_service.dart';
import 'package:workspace_pilot/projects/project_workspace_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ProjectWorkspaceService creates full skeleton with displayName, MEMORY.md, HANDOFF.md, and assets/', () async {
    final tmp = await Directory.systemTemp.createTemp('workspace_pilot_proj_v330_');
    try {
      final info = await ProjectWorkspaceService.shared.createProject(
        name: '项目儲蓄對比',
        goal: '比較 GS 與 GC 核心回報',
        overrideRoot: tmp,
      );
      expect(info.label, '项目儲蓄對比');
      expect(info.hasMemory, isTrue);
      expect(info.hasHandoff, isTrue);
      expect(info.hasLedger, isTrue);
      expect(Directory('${info.hostPath}/assets').existsSync(), isTrue);
      expect(File('${info.hostPath}/MEMORY.md').existsSync(), isTrue);
      expect(File('${info.hostPath}/.workspace-pilot/HANDOFF.md').existsSync(), isTrue);
      expect(File('${info.hostPath}/.workspace-pilot/project.json').existsSync(), isTrue);

      final snap = await ProjectWorkspaceService.shared.loadSnapshot(info.hostPath);
      expect(snap, isNotNull);
      expect(snap!.label, '项目儲蓄對比');
      expect(snap.handoffMd, contains('跨对话自动交接'));
      expect(snap.files.every((f) => !f.relativePath.contains('ulated/0')), isTrue);
    } finally {
      await tmp.delete(recursive: true);
    }
  });

  test('LongTermMemoryService redacts secrets and synthesizes local retrospection digest', () async {
    final memDir = await Directory.systemTemp.createTemp('workspace_pilot_ltm_v330_');
    final projRoot = await Directory.systemTemp.createTemp('workspace_pilot_ltm_proj_');
    try {
      await ProjectWorkspaceService.shared.createProject(
        name: 'DemoDeck',
        goal: '輸出香港繁體簡報',
        overrideRoot: projRoot,
      );
      await LongTermMemoryService.shared.saveContent(
        '偏好：PingFang HK\nkey=sk-1234567890abcdefghijklmnop',
        overrideDir: memDir,
      );
      final loaded = await LongTermMemoryService.shared.load(overrideDir: memDir);
      expect(loaded.content, isNot(contains('sk-1234567890')));
      expect(loaded.content, contains('[REDACTED]'));

      final reviewed = await LongTermMemoryService.shared.runLocalRetrospection(
        overrideDir: memDir,
        overrideProjectsRoot: projRoot,
      );
      expect(reviewed.lastRetrospectionAt, isNotNull);
      expect(reviewed.substantiveTurnCount, 0);
      expect(reviewed.content, contains('DemoDeck'));
    } finally {
      await memDir.delete(recursive: true);
      await projRoot.delete(recursive: true);
    }
  });
}
