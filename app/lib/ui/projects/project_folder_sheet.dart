import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../projects/project_workspace_service.dart';
import '../../state/sessions_state.dart';
import '../../state/workspaces_state.dart';
import '../common/app_dialog.dart';
import '../common/app_sheet.dart';
import '../common/brief_notice.dart';
import '../common/list_page_row.dart';
import '../common/m3e_components.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';

/// Opens the Codex-style Local Project Folder manager sheet on both Android Phone & Tablet.
Future<void> showProjectFolderSheet(
  BuildContext context, {
  ValueChanged<String>? onInsertPrompt,
}) =>
    showAppSheet<void>(
      context,
      isScrollControlled: true,
      builder: (_) => ProjectFolderSheet(onInsertPrompt: onInsertPrompt),
    );

class ProjectFolderSheet extends ConsumerStatefulWidget {
  const ProjectFolderSheet({super.key, this.onInsertPrompt});

  final ValueChanged<String>? onInsertPrompt;

  @override
  ConsumerState<ProjectFolderSheet> createState() => _ProjectFolderSheetState();
}

class _ProjectFolderSheetState extends ConsumerState<ProjectFolderSheet> {
  final _service = ProjectWorkspaceService.shared;
  List<LocalProjectInfo> _projects = const [];
  String _rootHint = '';
  String? _loadError;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    try {
      final root = await _service.resolveProjectsRoot();
      final list = await _service.listProjects();
      if (!mounted) return;
      setState(() {
        _rootHint = root.guestPath;
        _projects = list;
        _loadError = null;
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loadError = error.toString();
          _loading = false;
        });
      }
    }
  }

  Future<void> _createNew() async {
    final l10n = context.l10n;
    final result = await showAppDialog<({String name, String goal})>(
      context: context,
      builder: (_) => const _CreateProjectDialog(),
    );
    if (result == null || !mounted) return;

    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    LocalProjectInfo? created;
    try {
      final project = await _service.createProject(name: result.name, goal: result.goal);
      created = project;
      if (!mounted) return;
      await _bindAndSwitch(project);
      if (mounted) {
        Navigator.of(context).pop();
        messenger?.showBriefNotice(l10n.viewProjectCreatedNotice(project.name));
      }
    } catch (e) {
      final message = created == null
          ? l10n.viewProjectCreateFailed(e.toString())
          : l10n.viewProjectCreatedSwitchFailed(created.name, e.toString());
      messenger?.showSnackBar(SnackBar(content: Text(message)));
      if (mounted) await _reload();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _bindAndSwitch(LocalProjectInfo project) async {
    final ws = await ref.read(workspacesProvider.notifier).add(project.guestPath);
    if (!mounted) return;
    await ref.read(workspacePrefsProvider.notifier).select(ws.workspaceId);
    if (!mounted) return;
    ref.read(currentSessionProvider.notifier).select(null);
  }

  Future<void> _importIntoProject(LocalProjectInfo project) async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final picked = await FilePicker.pickFiles();
      if (picked.isEmpty || !mounted) return;
      final files = [
        for (final pf in picked)
          if (pf.path != null && pf.path!.isNotEmpty) File(pf.path!),
      ];
      final rels = await _service.importFilesIntoProject(projectHostPath: project.hostPath, sourceFiles: files);
      if (!mounted) return;
      if (rels.isNotEmpty) {
        widget.onInsertPrompt?.call(rels.map((r) => '@$r').join(' '));
        await _reload();
        if (mounted) {
          messenger?.showBriefNotice(l10n.viewProjectImportedNotice(rels.length));
        }
      }
    } catch (e) {
      messenger?.showSnackBar(SnackBar(content: Text(l10n.viewProjectImportFailed(e.toString()))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final scheme = Theme.of(context).colorScheme;
    final activeWs = ref.watch(selectedWorkspaceProvider);
    const margin = EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 12);

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.82),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SheetTitleBar(l10n.viewProjectTitle),
              Padding(
                padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 12),
                child: Text(
                  _rootHint.isEmpty ? l10n.viewProjectIntroDefault : l10n.viewProjectIntroPath(_rootHint),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
              SheetGroup(
                margin: margin,
                children: [
                  ListPageRow(
                    icon: Icons.create_new_folder_outlined,
                    title: l10n.viewProjectNewTitle,
                    subtitle: l10n.viewProjectNewSubtitle,
                    subtitleMaxLines: 2,
                    chevron: false,
                    onTap: _busy ? null : _createNew,
                  ),
                  if (activeWs != null)
                    ListPageRow(
                      icon: AppIcons.conversations,
                      title: l10n.viewProjectSwitchDefault,
                      chevron: false,
                      onTap: () {
                        unawaited(ref.read(workspacePrefsProvider.notifier).select(null));
                        Navigator.of(context).pop();
                      },
                    ),
                ],
              ),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: M3ExpressiveLoadingIndicator(size: 28, contained: false)),
                )
              else if (_projects.isNotEmpty)
                SheetGroup(
                  title: l10n.viewProjectExistingGroup(_projects.length),
                  margin: margin,
                  children: [
                    for (final p in _projects)
                      ListPageRow(
                        icon: Icons.folder_rounded,
                        title: p.label,
                        subtitle:
                            '${l10n.viewProjectFileCount(p.fileCount)}${p.hasMemory ? l10n.viewProjectMemoryReadySuffix : ''}${p.hasHandoff ? (isZh ? ' · 自动交接' : ' · Auto-handoff') : ''}',
                        subtitleMaxLines: 2,
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: l10n.viewProjectImportTooltip,
                              icon: const Icon(Icons.upload_file_outlined, size: 20),
                              onPressed: () => unawaited(_importIntoProject(p)),
                            ),
                            if (activeWs?.path == p.guestPath)
                              Icon(Icons.check_rounded, size: 20, color: scheme.primary),
                          ],
                        ),
                        onTap: () async {
                          try {
                            await _bindAndSwitch(p);
                            if (context.mounted) Navigator.of(context).pop();
                          } catch (error) {
                            if (context.mounted) {
                              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                                SnackBar(content: Text(l10n.viewProjectSwitchFailed(error.toString()))),
                              );
                            }
                          }
                        },
                      ),
                  ],
                ),
              if (_loadError != null)
                Padding(
                  padding: margin,
                  child: Text(l10n.viewProjectReadFailed(_loadError!), style: TextStyle(color: scheme.error)),
                ),
              const SizedBox(height: 6),
            ],
          ),
        ),
      ),
    );
  }
}

class _CreateProjectDialog extends StatefulWidget {
  const _CreateProjectDialog();

  @override
  State<_CreateProjectDialog> createState() => _CreateProjectDialogState();
}

class _CreateProjectDialogState extends State<_CreateProjectDialog> {
  final _nameCtrl = TextEditingController();
  final _goalCtrl = TextEditingController();

  @override
  void dispose() {
    _nameCtrl.dispose();
    _goalCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.viewProjectDialogTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _nameCtrl,
            autofocus: true,
            decoration: InputDecoration(
              labelText: l10n.viewProjectNameLabel,
              hintText: l10n.viewProjectNameHint,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _goalCtrl,
            maxLines: 2,
            decoration: InputDecoration(
              labelText: l10n.viewProjectGoalLabel,
              hintText: l10n.viewProjectGoalHint,
              border: const OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonCancel)),
        FilledButton(
          onPressed: () {
            final n = _nameCtrl.text.trim();
            if (n.isEmpty) return;
            Navigator.pop(context, (name: n, goal: _goalCtrl.text.trim()));
          },
          child: Text(l10n.viewProjectCreateEnter),
        ),
      ],
    );
  }
}
