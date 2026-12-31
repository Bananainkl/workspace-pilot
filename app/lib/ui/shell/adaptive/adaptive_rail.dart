// The folded conversation list of a wide window: a
// column of round keys, like Workspace Pilot Web's 56px sidebar rail.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../../state/connection_state.dart' show hostNameProvider;
import '../../../state/hosts_state.dart' show activeHostProvider;
import '../../chat/chat_header.dart';
import '../../common/m3e_components.dart';
import '../../common/status_dot.dart';
import '../../remote/host_status.dart';
import '../../theme/app_icons.dart';
import '../page_frame.dart' show GlassIconButton;
import 'adaptive_layout.dart';

/// The rail: ≡ (the whole list) and search on top, level with the chat
/// header's keys; the host, 网页版 and 设置 at the bottom, level with the
/// composer's lower edge — the same three the drawer's identity bar holds.
///
/// ```
///  (≡)  ( 修复登录重复提交 )
///  (⌕)
///
///  (▢)
///  (◎)
///  (⚙)  ( 输入消息…        )
/// ```
///
/// No strip behind the keys: they float on the page like the header's.
class AdaptiveRail extends ConsumerWidget {
  const AdaptiveRail({
    super.key,
    required this.onMenu,
    required this.menuTooltip,
    required this.onSearch,
    required this.onHost,
    required this.onWeb,
    required this.onSettings,
    this.onWorkbench,
    this.onCommandPalette,
  });

  final VoidCallback onMenu;
  final String menuTooltip;
  final VoidCallback onSearch;
  final VoidCallback onHost;
  final VoidCallback onWeb;
  final VoidCallback onSettings;
  final VoidCallback? onWorkbench;
  final VoidCallback? onCommandPalette;

  /// Top of the first key: centred on the chat header's bar.
  static double topOf(BuildContext context) =>
      MediaQuery.paddingOf(context).top + (ChatHeader.barHeightOf(context) - AdaptiveMetrics.key) / 2;

  /// Gap under the last key: the composer's (8 above the gesture bar, or the
  /// screen edge, plus its own 8).
  static double bottomOf(BuildContext context) => math.max(MediaQuery.paddingOf(context).bottom, 8) + 8;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final host = ref.watch(activeHostProvider);
    final rawLocalName = l10n.commonThisPhone == 'This phone' && MediaQuery.sizeOf(context).shortestSide >= 600
        ? 'This tablet'
        : l10n.commonThisPhone;
    final name = ref.watch(hostNameProvider(host)) ?? (host.isLocal ? rawLocalName : l10n.commonRemoteHost);
    final status = watchHostStatus(ref, host, showRelayPath: true);
    const toolbarPad = 6.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        MediaQuery.paddingOf(context).left + AdaptiveMetrics.edge - toolbarPad,
        math.max(0.0, topOf(context) - toolbarPad),
        AdaptiveMetrics.edge - toolbarPad,
        math.max(0.0, bottomOf(context) - toolbarPad),
      ),
      // Two Material 3 Expressive vertical floating toolbars pinned to the ends.
      child: BackdropGroup(
        child: Stack(
          children: [
            Align(
              alignment: Alignment.topCenter,
              child: M3ExpressiveFloatingToolbar(
                axis: Axis.vertical,
                spacing: AdaptiveMetrics.gap,
                padding: const EdgeInsets.all(toolbarPad),
                children: [
                  GlassIconButton(
                    key: const ValueKey('rail-menu'),
                    icon: AppIcons.menu,
                    tooltip: menuTooltip,
                    onPressed: onMenu,
                  ),
                  GlassIconButton(
                    key: const ValueKey('rail-search'),
                    icon: AppIcons.search,
                    tooltip: l10n.shellSearchChats,
                    onPressed: onSearch,
                  ),
                  if (onWorkbench != null)
                    GlassIconButton(
                      key: const ValueKey('rail-workbench'),
                      icon: Icons.auto_awesome_outlined,
                      tooltip: l10n.viewRailWorkbenchTooltip,
                      onPressed: onWorkbench!,
                    ),
                  if (onCommandPalette != null)
                    GlassIconButton(
                      key: const ValueKey('rail-palette'),
                      icon: Icons.bolt_rounded,
                      tooltip: l10n.viewRailCommandsTooltip,
                      onPressed: onCommandPalette!,
                    ),
                ],
              ),
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: M3ExpressiveFloatingToolbar(
                axis: Axis.vertical,
                spacing: AdaptiveMetrics.gap,
                padding: const EdgeInsets.all(toolbarPad),
                children: [
                  GlassIconButton(
                    key: const ValueKey('rail-settings'),
                    icon: AppIcons.settings,
                    tooltip: '${l10n.commonSettings} · $name (${status.label})',
                    onPressed: onSettings,
                    badge: StatusDot(tone: status.tone, size: 7),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
