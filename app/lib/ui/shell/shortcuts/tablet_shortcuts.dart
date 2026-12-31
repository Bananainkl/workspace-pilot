import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/theme.dart';

/// Descriptor for a global tablet/desktop keyboard shortcut.
@immutable
class ShortcutSpec {
  const ShortcutSpec({
    required this.id,
    required this.label,
    required this.category,
    required this.keyLabel,
    required this.activator,
  });

  final String id;
  final String label;
  final String category;
  final String keyLabel;
  final SingleActivator activator;
}

class OpenCommandPaletteIntent extends Intent {
  const OpenCommandPaletteIntent();
}

class NewConversationIntent extends Intent {
  const NewConversationIntent();
}

class ToggleSidebarIntent extends Intent {
  const ToggleSidebarIntent();
}

class ToggleWorkbenchIntent extends Intent {
  const ToggleWorkbenchIntent();
}

class SwitchWorkbenchTabIntent extends Intent {
  const SwitchWorkbenchTabIntent(this.index);
  final int index;
}

class OpenHostSwitcherIntent extends Intent {
  const OpenHostSwitcherIntent();
}

class OpenShortcutSheetIntent extends Intent {
  const OpenShortcutSheetIntent();
}

class OpenAnnotateCanvasIntent extends Intent {
  const OpenAnnotateCanvasIntent();
}

class CycleSessionIntent extends Intent {
  const CycleSessionIntent(this.delta);
  final int delta;
}

/// Platform-aware modifier: `Meta (⌘)` on iPadOS/macOS, `Control (Ctrl)` on Android/Xiaomi Pad 8 Pro.
/// Deliberately avoids HyperOS Workstation reserved hotkeys (`Meta+Arrows`, `Alt+Tab`, `Alt+F4`).
bool get useMetaPrimaryModifier =>
    defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.macOS;

String get primaryModifierLabel => useMetaPrimaryModifier ? '⌘' : 'Ctrl';

SingleActivator _primary(LogicalKeyboardKey key, {bool shift = false}) => SingleActivator(
  key,
  control: !useMetaPrimaryModifier,
  meta: useMetaPrimaryModifier,
  shift: shift,
);

/// Canonical shortcut table shared by [TabletShortcutsHost] and [showShortcutCheatSheet].
List<ShortcutSpec> buildTabletShortcutSpecs({bool isZh = true}) {
  final mod = primaryModifierLabel;
  return [
    ShortcutSpec(
      id: 'command_palette',
      label: isZh ? '打开全局命令面板（搜会话/引擎/功能）' : 'Open command palette (chats / engines / actions)',
      category: isZh ? '工作台导航' : 'Navigation',
      keyLabel: '$mod + K',
      activator: _primary(LogicalKeyboardKey.keyK),
    ),
    ShortcutSpec(
      id: 'new_session',
      label: isZh ? '新建对话' : 'New chat',
      category: isZh ? '工作台导航' : 'Navigation',
      keyLabel: '$mod + N',
      activator: _primary(LogicalKeyboardKey.keyN),
    ),
    ShortcutSpec(
      id: 'toggle_sidebar',
      label: isZh ? '折叠 / 展开左侧会话栏' : 'Toggle left sidebar',
      category: isZh ? '工作台导航' : 'Navigation',
      keyLabel: '$mod + B',
      activator: _primary(LogicalKeyboardKey.keyB),
    ),
    ShortcutSpec(
      id: 'toggle_workbench',
      label: isZh ? '折叠 / 展开右侧工作台' : 'Toggle right workbench',
      category: isZh ? '工作台导航' : 'Navigation',
      keyLabel: '$mod + J',
      activator: _primary(LogicalKeyboardKey.keyJ),
    ),
    ShortcutSpec(
      id: 'host_switcher',
      label: isZh ? '切换主机 / 引擎（Workspace Pilot / Codex / Hermes）' : 'Switch host / engine (Workspace Pilot / Codex / Hermes)',
      category: isZh ? '引擎与会话' : 'Engines & Chats',
      keyLabel: '$mod + Shift + E',
      activator: _primary(LogicalKeyboardKey.keyE, shift: true),
    ),
    ShortcutSpec(
      id: 'prev_session',
      label: isZh ? '切换到上一个会话' : 'Previous chat',
      category: isZh ? '引擎与会话' : 'Engines & Chats',
      keyLabel: 'Alt + ↑',
      activator: const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true),
    ),
    ShortcutSpec(
      id: 'next_session',
      label: isZh ? '切换到下一个会话' : 'Next chat',
      category: isZh ? '引擎与会话' : 'Engines & Chats',
      keyLabel: 'Alt + ↓',
      activator: const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true),
    ),
    ShortcutSpec(
      id: 'workbench_1',
      label: isZh ? '工作台：会话详情' : 'Workbench: Details',
      category: isZh ? '右侧工作台' : 'Workbench',
      keyLabel: '$mod + 1',
      activator: _primary(LogicalKeyboardKey.digit1),
    ),
    ShortcutSpec(
      id: 'workbench_2',
      label: isZh ? '工作台：双栏 Diff 审查' : 'Workbench: Split diff',
      category: isZh ? '右侧工作台' : 'Workbench',
      keyLabel: '$mod + 2',
      activator: _primary(LogicalKeyboardKey.digit2),
    ),
    ShortcutSpec(
      id: 'workbench_3',
      label: isZh ? '工作台：停靠终端' : 'Workbench: Terminal',
      category: isZh ? '右侧工作台' : 'Workbench',
      keyLabel: '$mod + 3',
      activator: _primary(LogicalKeyboardKey.digit3),
    ),
    ShortcutSpec(
      id: 'workbench_4',
      label: isZh ? '工作台：3:2 实时虚拟屏' : 'Workbench: 3:2 virtual display',
      category: isZh ? '右侧工作台' : 'Workbench',
      keyLabel: '$mod + 4',
      activator: _primary(LogicalKeyboardKey.digit4),
    ),
    ShortcutSpec(
      id: 'workbench_5',
      label: isZh ? '工作台：Ops 驾驶舱（Memory / Skills / Cron）' : 'Workbench: Ops cockpit (Memory / Skills / Cron)',
      category: isZh ? '右侧工作台' : 'Workbench',
      keyLabel: '$mod + 5',
      activator: _primary(LogicalKeyboardKey.digit5),
    ),
    ShortcutSpec(
      id: 'annotate_canvas',
      label: isZh ? 'Focus Pen Pro 截图标注画布' : 'Focus Pen annotation canvas',
      category: isZh ? '触控笔与效率' : 'Stylus & Tools',
      keyLabel: '$mod + Shift + A',
      activator: _primary(LogicalKeyboardKey.keyA, shift: true),
    ),
    ShortcutSpec(
      id: 'shortcut_sheet',
      label: isZh ? '查看键盘快捷键速查表' : 'Show keyboard shortcuts',
      category: isZh ? '触控笔与效率' : 'Stylus & Tools',
      keyLabel: '$mod + /',
      activator: _primary(LogicalKeyboardKey.slash),
    ),
  ];
}

/// Wraps [HomeShell] with global tablet/desktop hardware keyboard shortcuts without rebuilding chat rows.
///
/// Uses [HardwareKeyboard.instance] guarded by [ModalRoute.isCurrent] so shortcuts
/// (`Ctrl+K`, `Ctrl+J`, `Ctrl+B`, `Ctrl+1..5`) work reliably on Xiaomi Pad 8 Pro Focus
/// Keyboard and iPadOS Magic Keyboard even when no [TextField] is focused or after
/// popping a child route.
class TabletShortcutsHost extends StatefulWidget {
  const TabletShortcutsHost({
    super.key,
    required this.onCommandPalette,
    required this.onNewConversation,
    required this.onToggleSidebar,
    required this.onToggleWorkbench,
    required this.onSwitchWorkbenchTab,
    required this.onOpenHostSwitcher,
    required this.onOpenAnnotateCanvas,
    required this.onCycleSession,
    required this.onShowCheatSheet,
    required this.child,
  });

  final VoidCallback onCommandPalette;
  final VoidCallback onNewConversation;
  final VoidCallback onToggleSidebar;
  final VoidCallback onToggleWorkbench;
  final ValueChanged<int> onSwitchWorkbenchTab;
  final VoidCallback onOpenHostSwitcher;
  final VoidCallback onOpenAnnotateCanvas;
  final ValueChanged<int> onCycleSession;
  final VoidCallback onShowCheatSheet;
  final Widget child;

  @override
  State<TabletShortcutsHost> createState() => _TabletShortcutsHostState();
}

class _TabletShortcutsHostState extends State<TabletShortcutsHost> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKey);
    super.dispose();
  }

  bool _handleKey(KeyEvent event) {
    if (event is! KeyDownEvent || !mounted) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;

    final hw = HardwareKeyboard.instance;
    final primary = useMetaPrimaryModifier ? hw.isMetaPressed : hw.isControlPressed;
    final otherPrimary = useMetaPrimaryModifier ? hw.isControlPressed : hw.isMetaPressed;
    final shift = hw.isShiftPressed;
    final alt = hw.isAltPressed;
    final key = event.logicalKey;

    if (alt && !primary && !otherPrimary && !shift) {
      if (key == LogicalKeyboardKey.arrowUp) {
        widget.onCycleSession(-1);
        return true;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        widget.onCycleSession(1);
        return true;
      }
      return false;
    }

    if (!primary || otherPrimary || alt) return false;

    if (shift) {
      if (key == LogicalKeyboardKey.keyE) {
        widget.onOpenHostSwitcher();
        return true;
      }
      if (key == LogicalKeyboardKey.keyA) {
        widget.onOpenAnnotateCanvas();
        return true;
      }
      return false;
    }

    if (key == LogicalKeyboardKey.keyK) {
      widget.onCommandPalette();
      return true;
    }
    if (key == LogicalKeyboardKey.keyN) {
      widget.onNewConversation();
      return true;
    }
    if (key == LogicalKeyboardKey.keyB) {
      widget.onToggleSidebar();
      return true;
    }
    if (key == LogicalKeyboardKey.keyJ) {
      widget.onToggleWorkbench();
      return true;
    }
    if (key == LogicalKeyboardKey.slash) {
      widget.onShowCheatSheet();
      return true;
    }
    if (key == LogicalKeyboardKey.digit1) {
      widget.onSwitchWorkbenchTab(0);
      return true;
    }
    if (key == LogicalKeyboardKey.digit2) {
      widget.onSwitchWorkbenchTab(1);
      return true;
    }
    if (key == LogicalKeyboardKey.digit3) {
      widget.onSwitchWorkbenchTab(2);
      return true;
    }
    if (key == LogicalKeyboardKey.digit4) {
      widget.onSwitchWorkbenchTab(3);
      return true;
    }
    if (key == LogicalKeyboardKey.digit5) {
      widget.onSwitchWorkbenchTab(4);
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Reusable desktop/trackpad hover + secondary-click (right-click) wrapper with Apple HIG feedback.
class PointerHoverTile extends StatefulWidget {
  const PointerHoverTile({
    super.key,
    required this.child,
    this.onTap,
    this.onSecondaryTapDown,
    this.borderRadius = const BorderRadius.all(Radius.circular(10)),
  });

  final Widget child;
  final VoidCallback? onTap;
  final GestureTapDownCallback? onSecondaryTapDown;
  final BorderRadius borderRadius;

  @override
  State<PointerHoverTile> createState() => _PointerHoverTileState();
}

class _PointerHoverTileState extends State<PointerHoverTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = WorkbenchTokens.of(context);
    return MouseRegion(
      cursor: widget.onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onSecondaryTapDown: widget.onSecondaryTapDown,
        child: AnimatedContainer(
          duration: AppMotion.quick,
          decoration: BoxDecoration(
            color: _hovered ? tokens.hoverSurface : Colors.transparent,
            borderRadius: widget.borderRadius,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// Shows the Apple HIG keyboard shortcuts cheat sheet modal (`Ctrl/Cmd + /`).
Future<void> showShortcutCheatSheet(BuildContext context) {
  final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
  final specs = buildTabletShortcutSpecs(isZh: isZh);
  final categories = <String, List<ShortcutSpec>>{};
  for (final spec in specs) {
    categories.putIfAbsent(spec.category, () => []).add(spec);
  }
  return showDialog<void>(
    context: context,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      final tokens = WorkbenchTokens.of(ctx);
      return Dialog(
        backgroundColor: tokens.surfaceElevated,
        shape: RoundedSuperellipseBorder(
          borderRadius: AppShape.radiusLg,
          side: BorderSide(color: tokens.borderStrong, width: tokens.highContrast ? 1.5 : 0.75),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 560),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.keyboard_rounded, color: scheme.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        isZh ? 'Workspace Pilot 平板工作台快捷键' : 'Workspace Pilot Keyboard Shortcuts',
                        style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    IconButton(
                      tooltip: isZh ? '关闭' : 'Close',
                      onPressed: () => Navigator.of(ctx).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView(
                    children: [
                      for (final entry in categories.entries) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
                          child: Text(
                            entry.key,
                            style: Theme.of(ctx).textTheme.labelMedium?.copyWith(
                              color: scheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        for (final spec in entry.value)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                            child: Row(
                              children: [
                                Expanded(child: Text(spec.label, style: Theme.of(ctx).textTheme.bodyMedium)),
                                const SizedBox(width: 12),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: scheme.surfaceContainerHighest,
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: tokens.borderStrong, width: 0.75),
                                  ),
                                  child: Text(
                                    spec.keyLabel,
                                    style: AppType.mono(size: 11, weight: FontWeight.w600),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
