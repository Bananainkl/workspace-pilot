// Permanent quiet metadata footer anchored directly below the Q&A reply
// content: shows live elapsed time / active step while running (tap for turn
// trajectory, long-press for step stats) and the conversation's permission mode
// permanently (tap to adjust permissions, or disable auto-approve).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../../state/chat_state.dart';
import '../../../state/run_pulse.dart';
import '../../../state/session_modes.dart';
import '../../common/smooth_size.dart';
import '../../features/feature_format.dart' show permissionName;
import '../../theme/app_icons.dart';
import '../../theme/theme.dart';
import '../run_info.dart';
import '../trajectory_sheet.dart';
import 'live_clock.dart';
import 'plus_panel.dart' show showPermissionSheet;

/// Anchored below the latest Q&A reply inside [ChatList].
class ReplyStatusFooter extends ConsumerStatefulWidget {
  const ReplyStatusFooter({super.key, required this.sessionId});

  final String sessionId;

  @override
  ConsumerState<ReplyStatusFooter> createState() => _ReplyStatusFooterState();
}

class _ReplyStatusFooterState extends ConsumerState<ReplyStatusFooter> {
  Timer? _statsTimer;

  @override
  void dispose() {
    _statsTimer?.cancel();
    super.dispose();
  }

  void _showStats() {
    _statsTimer?.cancel();
    _statsTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _statsTimer = null);
    });
    setState(() {});
  }

  void _openTrajectory() {
    final turn = ref.read(chatProvider(widget.sessionId)).runningTurn?.turn;
    if (turn == null) return;
    showTrajectorySheet(context, sessionId: widget.sessionId, turn: turn);
  }

  static String _formatStats(RunActivity a, double tps) {
    final since = a.since;
    final step = since == null ? null : formatClock(LiveElapsed.elapsedSince(since, a.skew));
    final speed = tps >= 1 ? appL10n.chatTokensPerSecond(tps.round()) : appL10n.chatNoTokensStreaming;
    return [if (step != null) appL10n.chatCurrentStep(step), speed].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final sessionId = widget.sessionId;
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dsh = WorkspacePilotColors.of(context);

    final activity = ref.watch(runActivityProvider(sessionId));
    final autoApprove = ref.watch(chatProvider(sessionId).select((s) => s.autoApprove));
    final modes = ref.watch(sessionModesProvider(sessionId));

    final fg = colors.onSurfaceVariant;
    final bg = colors.surfaceContainerHigh;
    final border = colors.outlineVariant.withValues(alpha: 0.6);
    final textStyle = AppType.tabular(
      theme.textTheme.labelSmall!.copyWith(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: fg,
        height: 1.2,
      ),
    );

    final permissionLabel = autoApprove ? l10n.chatAutoApproving : permissionName(modes.preset ?? 'workspace-write');
    final permissionIcon = autoApprove ? Icons.verified_user_outlined : Icons.admin_panel_settings_outlined;
    final permissionSemantic = autoApprove
        ? l10n.chatAutoApproveCommands
        : l10n.nearbyPermissionPill(permissionLabel);

    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _RunningTimerSlot(
              sessionId: sessionId,
              activity: activity,
              fg: fg,
              bg: bg,
              border: border,
              warning: dsh.warning,
              onSurface: colors.onSurface,
              textStyle: textStyle,
              onTapHint: l10n.chatViewTurnTrace,
              onTap: _openTrajectory,
              onLongPress: _showStats,
              showStats: _statsTimer != null,
              formatStats: _formatStats,
            ),
            _QuietFooterChip(
              key: const ValueKey('reply-footer-permission'),
              height: 28,
              background: bg,
              borderColor: border,
              semanticLabel: permissionSemantic,
              onTapHint: autoApprove ? l10n.commonClose : null,
              onTap: () {
                if (autoApprove) {
                  ref.read(chatProvider(sessionId).notifier).setAutoApprove(false);
                } else {
                  unawaited(showPermissionSheet(context, sessionId));
                }
              },
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(permissionIcon, size: 13, color: fg),
                  const SizedBox(width: 5),
                  Text(
                    permissionLabel,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: textStyle,
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    autoApprove ? AppIcons.close : AppIcons.disclosure,
                    size: 13,
                    color: fg,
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

/// Isolated timer chip so streaming pulse ticks never rebuild the static permission chip.
class _RunningTimerSlot extends ConsumerWidget {
  const _RunningTimerSlot({
    required this.sessionId,
    required this.activity,
    required this.fg,
    required this.bg,
    required this.border,
    required this.warning,
    required this.onSurface,
    required this.textStyle,
    required this.onTapHint,
    required this.onTap,
    required this.onLongPress,
    required this.showStats,
    required this.formatStats,
  });

  final String sessionId;
  final RunActivity? activity;
  final Color fg;
  final Color bg;
  final Color border;
  final Color warning;
  final Color onSurface;
  final TextStyle textStyle;
  final String onTapHint;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final bool showStats;
  final String Function(RunActivity, double) formatStats;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pulse = ref.watch(runPulseProvider(sessionId));
    return RepaintBoundary(
      child: ListenableBuilder(
        listenable: pulse,
        builder: (context, _) {
          final compacting = pulse.compactingSince;
          final shown = compacting != null
              ? compactionActivity(ref.read(chatProvider(sessionId)), compacting)
              : activity;
          return SmoothSize(
            duration: AppMotion.of(context, AppMotion.standard),
            curve: AppMotion.std,
            child: shown == null
                ? const SizedBox.shrink()
                : _QuietFooterChip(
                    key: const ValueKey('reply-footer-timer'),
                    height: 28,
                    background: bg,
                    borderColor: shown.waiting ? warning.withValues(alpha: 0.5) : border,
                    semanticLabel: '${shown.title} ${shown.detail}',
                    onTapHint: onTapHint,
                    onTap: onTap,
                    onLongPress: onLongPress,
                    child: LiveElapsed(
                      since: shown.turnStart ?? shown.since,
                      skew: shown.skew,
                      builder: (context, elapsed) {
                        final clock = elapsed == null ? null : formatClock(elapsed);
                        final label = showStats
                            ? formatStats(shown, pulse.tokensPerSecond)
                            : shown.detail.isNotEmpty
                            ? '${shown.title} · ${shown.detail}'
                            : shown.title;
                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.schedule_rounded,
                              size: 13,
                              color: shown.waiting ? warning : fg,
                            ),
                            if (clock != null) ...[
                              const SizedBox(width: 4),
                              Text(
                                clock,
                                style: textStyle.copyWith(
                                  color: shown.waiting ? warning : onSurface,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: textStyle,
                              ),
                            ),
                            const SizedBox(width: 2),
                            Icon(AppIcons.disclosure, size: 13, color: fg),
                          ],
                        );
                      },
                    ),
                  ),
          );
        },
      ),
    );
  }
}

class _QuietFooterChip extends StatelessWidget {
  const _QuietFooterChip({
    super.key,
    required this.height,
    required this.background,
    required this.borderColor,
    required this.semanticLabel,
    required this.onTap,
    required this.child,
    this.onTapHint,
    this.onLongPress,
  });

  final double height;
  final Color background;
  final Color borderColor;
  final String semanticLabel;
  final String? onTapHint;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticLabel,
      onTapHint: onTapHint,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: background,
        shape: StadiumBorder(side: BorderSide(color: borderColor, width: 0.6)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: height, maxWidth: 260),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
