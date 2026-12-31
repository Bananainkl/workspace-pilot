import 'dart:io';

import 'package:workspace_pilot/projects/project_workspace_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempRoot;
  const service = ProjectWorkspaceService.shared;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('workspace_pilot_project_test_');
  });

  tearDown(() {
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  test('project names cannot resolve to the parent or a hidden directory', () {
    for (final name in ['.', '..', '.hidden']) {
      final slug = service.sanitizeProjectSlug(name);
      expect(slug, isNot('.'));
      expect(slug, isNot('..'));
      expect(slug.startsWith('.'), isFalse);
      expect(slug, isNot(contains(Platform.pathSeparator)));
    }
  });

  test('new projects get isolated folders and persistent memory files', () async {
    final project = await service.createProject(
      name: 'Client Plan',
      goal: 'Compare two products',
      overrideRoot: tempRoot,
      overrideGuestRoot: '/projects',
    );

    expect(project.name, 'Client-Plan');
    expect(project.guestPath, '/projects/Client-Plan');
    expect(Directory('${project.hostPath}/inputs').existsSync(), isTrue);
    expect(Directory('${project.hostPath}/outputs').existsSync(), isTrue);
    expect(File('${project.hostPath}/.workspace-pilot/PROJECT_MEMORY.md').readAsStringSync(), contains('Compare two products'));
    expect(File('${project.hostPath}/.workspace-pilot/TASK_LEDGER.md').existsSync(), isTrue);
  });

  test('same-named imported files are preserved with distinct destination names', () async {
    final project = await service.createProject(name: 'Import Test', overrideRoot: tempRoot);
    final firstDir = Directory('${tempRoot.path}/first')..createSync();
    final secondDir = Directory('${tempRoot.path}/second')..createSync();
    final first = File('${firstDir.path}/source.pdf')..writeAsStringSync('first');
    final second = File('${secondDir.path}/source.pdf')..writeAsStringSync('second');

    final imported = await service.importFilesIntoProject(
      projectHostPath: project.hostPath,
      sourceFiles: [first, second],
    );

    expect(imported, ['inputs/source.pdf', 'inputs/source (2).pdf']);
    expect(File('${project.hostPath}/inputs/source.pdf').readAsStringSync(), 'first');
    expect(File('${project.hostPath}/inputs/source (2).pdf').readAsStringSync(), 'second');
  });

  test('metadata writes reject a .workspace-pilot symlink that escapes the project', () async {
    final project = await service.createProject(name: 'Safe Project', overrideRoot: tempRoot);
    final outside = Directory('${tempRoot.path}/outside')..createSync();
    Directory('${project.hostPath}/.workspace-pilot').deleteSync(recursive: true);
    final link = '${project.hostPath}/.workspace-pilot';
    final result = Process.runSync('ln', ['-s', outside.path, link]);
    expect(result.exitCode, 0, reason: result.stderr.toString());

    await expectLater(
      service.saveMemory(projectHostPath: project.hostPath, content: 'unsafe'),
      throwsA(isA<FileSystemException>()),
    );
    expect(File('${outside.path}/PROJECT_MEMORY.md').existsSync(), isFalse);
  });
}
