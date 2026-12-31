import 'dart:io';

import 'package:workspace_pilot/ops/local_ops_service.dart';
import 'package:workspace_pilot/state/openai_relay_setup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('OpenAI Relay URL & Model Classification', () {
    test('normalizes bare relay origin to /v1 and preserves explicit version paths', () {
      expect(normalizeOpenAiRelayUrl('https://api.openai.com'), 'https://api.openai.com/v1');
      expect(normalizeOpenAiRelayUrl('https://api.openai.com/'), 'https://api.openai.com/v1');
      expect(normalizeOpenAiRelayUrl('https://api.openai.com/v1'), 'https://api.openai.com/v1');
    });

    test('separates ChatGPT primary chat models and image models cleanly', () {
      final classified = classifyRelayModels([
        'gpt-5.5',
        'gpt-6.2-sol',
        'gpt-image-2',
        'gpt-image-2.5-sunburst',
        'gpt-image-2.5',
        'gpt-5.3-codex-spark',
      ]);
      expect(classified.recommendedChatModel, 'gpt-6.2-sol');
      expect(classified.recommendedImageModel, 'gpt-image-2.5-sunburst');
      expect(classified.chatModels, containsAll(['gpt-6.2-sol', 'gpt-5.5', 'gpt-5.3-codex-spark']));
      expect(classified.imageModels, containsAll(['gpt-image-2.5-sunburst', 'gpt-image-2.5', 'gpt-image-2']));
    });

    test('ranks GPT-6.3+, semantic future versions, and demotes reserve models', () {
      final classified = classifyRelayModels([
        'gpt-5.5',
        'gpt-6.2-sol',
        'gpt-reserve',
        'gpt-6.3-astra',
        'codex-auto-review',
        'gpt-6.4-sol',
        'gpt-6.3-sol',
        'gpt-image-2.5-sunburst',
        'gpt-image-2.6-flare',
        'gpt-image-2.6-sunburst',
      ]);
      expect(classified.recommendedChatModel, 'gpt-6.4-sol');
      expect(classified.chatModels.indexOf('gpt-6.4-sol'), lessThan(classified.chatModels.indexOf('gpt-6.3-sol')));
      expect(classified.chatModels.indexOf('gpt-6.3-sol'), lessThan(classified.chatModels.indexOf('gpt-6.3-astra')));
      expect(classified.chatModels.indexOf('gpt-6.3-astra'), lessThan(classified.chatModels.indexOf('gpt-6.2-sol')));
      expect(classified.chatModels.last, anyOf('gpt-reserve', 'codex-auto-review'));
      expect(classified.chatModels.sublist(classified.chatModels.length - 2), containsAll(['gpt-reserve', 'codex-auto-review']));

      expect(classified.recommendedImageModel, 'gpt-image-2.6-sunburst');
      expect(
        classified.imageModels,
        orderedEquals(['gpt-image-2.6-sunburst', 'gpt-image-2.6-flare', 'gpt-image-2.5-sunburst']),
      );
    });
  });

  group('LocalOpsService pure-local filesystem closure', () {
    late Directory tempRoot;
    late LocalOpsService service;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('workspace_pilot_local_ops_');
      service = LocalOpsService(workspaceRoot: tempRoot.path);
    });

    tearDown(() async {
      if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
    });

    test('manages local Memory docs, Skills, and Checkpoint /rollback end-to-end', () async {
      final docs = await service.listMemoryDocuments();
      expect(docs.map((d) => d.name), containsAll(['MEMORY.md', 'USER.md']));

      await service.saveMemoryDocument(name: 'MEMORY.md', content: '# Updated Local Memory');
      final afterMem = await service.listMemoryDocuments();
      expect(afterMem.firstWhere((d) => d.name == 'MEMORY.md').content, '# Updated Local Memory');

      final skill = await service.createLocalSkill(
        name: 'Pad Audit',
        description: 'Audits 3:2 tablet layout',
        instructions: 'Check breakpoints and contrast.',
      );
      final skills = await service.listSkills();
      expect(
        skills.map((s) => s.id),
        containsAll(['pure-code-video', 'ai-image-prompt', 'docx', 'xlsx', 'pptx', skill.id]),
      );
      await service.setSkillEnabled(skill.id, false);
      expect((await service.listSkills()).firstWhere((s) => s.id == skill.id).enabled, isFalse);

      // Snapshot a workspace file, mutate it, then verify /rollback restores exact bytes.
      final target = File('${tempRoot.path}/demo.txt');
      await target.writeAsString('original-v1');
      final cp = await service.createCheckpoint(summary: 'Before edit', relativePaths: ['demo.txt']);
      await target.writeAsString('corrupted-v2');
      final restored = await service.rollbackCheckpoint(cp.id);
      expect(restored, 1);
      expect(await target.readAsString(), 'original-v1');
    });

    test('parses git worktree porcelain output', () {
      const sample = '''
worktree /repo/main
HEAD 1111111
branch refs/heads/main

worktree /repo/.workspace-pilot/worktrees/feat-pad
HEAD 2222222
branch refs/heads/feat/pad
''';
      final wts = LocalOpsService.parseGitWorktreePorcelain(sample);
      expect(wts, hasLength(2));
      expect(wts[0].isMain, isTrue);
      expect(wts[0].branch, 'main');
      expect(wts[1].isMain, isFalse);
      expect(wts[1].branch, 'feat/pad');
    });
  });
}
