import 'dart:convert';
import 'dart:io';

import 'package:workspace_pilot/state/commands_state.dart';
import 'package:workspace_pilot/ui_config/ui_config.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bundled = <String, List<String>>{
    pureCodeVideoSkillName: [
      'SKILL.md',
      'references/engine-benchmarks.md',
      'references/prompt-templates.md',
      'scripts/check_env.py',
      'scripts/render_card.mjs',
      'scripts/make_qa_sheet.py',
    ],
    aiImagePromptSkillName: [
      'SKILL.md',
      'references/prompt-formulas.md',
      'scripts/generate_image.mjs',
    ],
    docxSkillName: ['SKILL.md', 'scripts/docx_builder.py'],
    xlsxSkillName: ['SKILL.md', 'scripts/xlsx_builder.py'],
    pptxSkillName: ['SKILL.md', 'scripts/pptx_builder.py'],
  };

  for (final entry in bundled.entries) {
    final name = entry.key;
    final expectedFiles = entry.value;

    test('$name bundle is managed, within native size limits, and installs atomically', () async {
      final bundle = await loadUiSkillBundle(readAssetFromDisk, name);
      expect(bundle.name, name);
      expect(bundle.files.keys, containsAll(expectedFiles));
      expect(bundle.files.length, lessThanOrEqualTo(64));
      expect(bundle.writeOrder.last.key, 'SKILL.md');
      expect(isManagedUiSkill(bundle.skillMd), isTrue);
      expect(bundle.skillMd, contains('name: $name'));

      var totalBytes = 0;
      for (final fileContent in bundle.files.values) {
        final size = utf8.encode(fileContent).length;
        expect(size, lessThanOrEqualTo(512 * 1024));
        totalBytes += size;
      }
      expect(totalBytes, lessThanOrEqualTo(1024 * 1024));

      final root = tempRootfs();
      addTearDown(() => root.deleteSync(recursive: true));
      expect(await installUiSkill(root, bundle), UiSkillInstallResult.installed);
      final installedDir = Directory([root.path, 'root', '.dsh', 'skills', name].join('/'));
      for (final rel in expectedFiles) {
        expect(File([installedDir.path, rel].join('/')).existsSync(), isTrue, reason: 'missing $rel');
      }
    });
  }

  test('new chat slash skillCommandsProvider exposes all 5 zero-config flagship skills immediately', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final commands = container.read(skillCommandsProvider(null));
    expect(
      commands.map((c) => c.name),
      containsAll(bundled.keys),
    );
    expect(commands.every((c) => c.kind == SlashCommandKind.skill), isTrue);
  });
}
