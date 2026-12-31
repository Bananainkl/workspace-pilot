import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/sessions_state.dart';
import '../../state/workbench_state.dart';
import '../theme/theme.dart';
import 'shortcuts/tablet_shortcuts.dart';

/// Action item displayed inside the global `Ctrl/Cmd + K` Command Palette.
@immutable
class PaletteCommand {
  const PaletteCommand({
    required this.id,
    required this.title,
    required this.category,
    required this.icon,
    required this.onRun,
    this.subtitle,
    this.shortcut,
    this.keywords = '',
  });

  final String id;
  final String title;
  final String category;
  final IconData icon;
  final VoidCallback onRun;
  final String? subtitle;
  final String? shortcut;
  final String keywords;

  bool matches(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    final haystack = '$title $category ${subtitle ?? ''} $keywords'.toLowerCase();
    // Support multi-term token matching as well as subsequence fuzzy matching.
    final parts = q.split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
    return parts.every(haystack.contains);
  }
}

/// Opens the Apple HIG frosted Command Palette (`Ctrl/Cmd + K`), inspired by
/// `rusty4444/ares` and desktop IDE launchers.
Future<void> showCommandPalette(
  BuildContext context, {
  required List<PaletteCommand> commands,
}) {
  return showDialog<void>(
    context: context,
    barrierColor: WorkspacePilotSurfaces.of(context).scrim,
    builder: (ctx) => _CommandPaletteDialog(commands: commands),
  );
}

class _CommandPaletteDialog extends ConsumerStatefulWidget {
  const _CommandPaletteDialog({required this.commands});

  final List<PaletteCommand> commands;

  @override
  ConsumerState<_CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends ConsumerState<_CommandPaletteDialog> {
  final _queryController = TextEditingController();
  final _inputFocus = FocusNode();
  int _selectedIndex = 0;

  @override
  void initState() {
    super.initState();
    _queryController.addListener(() {
      setState(() => _selectedIndex = 0);
    });
  }

  @override
  void dispose() {
    _queryController.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  List<PaletteCommand> _allItems(BuildContext context) {
    final sessions = ref.watch(sessionsProvider).value ?? const [];
    final sessionCommands = <PaletteCommand>[
      for (final s in sessions.take(20))
        PaletteCommand(
          id: 'session:${s.sessionId}',
          title: (s.title?.trim().isNotEmpty ?? false) ? s.title!.trim() : s.sessionId,
          subtitle: s.cwd,
          category: '最近会话',
          icon: Icons.chat_bubble_outline_rounded,
          keywords: 'session chat 对话 ${s.sessionId}',
          onRun: () => ref.read(currentSessionProvider.notifier).select(s.sessionId),
        ),
    ];
    final combined = [...widget.commands, ...sessionCommands];
    final q = _queryController.text;
    return [
      for (final item in combined)
        if (item.matches(q)) item,
    ];
  }

  void _runItem(PaletteCommand item) {
    Navigator.of(context).pop();
    item.onRun();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event, List<PaletteCommand> filtered) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    if (filtered.isEmpty) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      setState(() => _selectedIndex = (_selectedIndex + 1) % filtered.length);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      setState(() => _selectedIndex = (_selectedIndex - 1 + filtered.length) % filtered.length);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      final idx = _selectedIndex.clamp(0, filtered.length - 1);
      _runItem(filtered[idx]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _allItems(context);
    final selected = filtered.isEmpty ? 0 : _selectedIndex.clamp(0, filtered.length - 1);
    final tokens = WorkbenchTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final mod = primaryModifierLabel;

    return Dialog(
      alignment: const Alignment(0, -0.35),
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      backgroundColor: tokens.surfaceElevated,
      shape: RoundedSuperellipseBorder(
        borderRadius: AppShape.radiusLg,
        side: BorderSide(color: tokens.borderStrong, width: tokens.highContrast ? 1.5 : 0.75),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620, maxHeight: 480),
        child: Focus(
          onKeyEvent: (node, event) => _handleKey(node, event, filtered),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
                child: Row(
                  children: [
                    Icon(Icons.search_rounded, color: scheme.primary, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        key: const ValueKey('command-palette-input'),
                        controller: _queryController,
                        focusNode: _inputFocus,
                        autofocus: true,
                        decoration: InputDecoration(
                          isDense: true,
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          hintText: '搜索会话、引擎或工作台面板',
                          hintStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text('$mod+K', style: AppType.mono(size: 11).copyWith(color: scheme.onSurfaceVariant)),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, thickness: 0.5, color: tokens.borderStrong),
              Flexible(
                child: filtered.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(28),
                        child: Text(
                          '没有匹配的命令或会话',
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
                        itemCount: filtered.length,
                        itemBuilder: (ctx, i) {
                          final item = filtered[i];
                          final isSelected = i == selected;
                          return MouseRegion(
                            cursor: SystemMouseCursors.click,
                            onEnter: (_) {
                              if (_selectedIndex != i) setState(() => _selectedIndex = i);
                            },
                            child: InkWell(
                              borderRadius: BorderRadius.circular(10),
                              onTap: () => _runItem(item),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                                decoration: BoxDecoration(
                                  color: isSelected ? tokens.activeSurface : Colors.transparent,
                                  borderRadius: BorderRadius.circular(10),
                                  border: isSelected && tokens.highContrast
                                      ? Border.all(color: tokens.focusRing, width: 1.5)
                                      : null,
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      item.icon,
                                      size: 18,
                                      color: isSelected ? scheme.primary : scheme.onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            item.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                                              fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                                            ),
                                          ),
                                          if (item.subtitle != null && item.subtitle!.isNotEmpty)
                                            Text(
                                              item.subtitle!,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                                                color: scheme.onSurfaceVariant,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      item.category,
                                      style: Theme.of(ctx).textTheme.labelSmall?.copyWith(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                    if (item.shortcut != null) ...[
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: scheme.surfaceContainerHighest,
                                          borderRadius: BorderRadius.circular(5),
                                        ),
                                        child: Text(
                                          item.shortcut!,
                                          style: AppType.mono(size: 10, weight: FontWeight.w600),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
              Divider(height: 1, thickness: 0.5, color: tokens.borderStrong),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Row(
                  children: [
                    Text(
                      '↑↓ 导航  ·  Enter 执行  ·  Esc 关闭',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    const Spacer(),
                    Text(
                      '当前工作台: ${ref.watch(workbenchProvider).mode.name}',
                      style: AppType.mono(size: 10).copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
