import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:workspace_pilot_client/workspace_pilot_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../projects/project_workspace_service.dart';
import '../../state/adaptive_layout_state.dart';
import '../../state/chat_state.dart';
import '../../state/workbench_state.dart';
import '../../state/workspaces_state.dart';
import '../../tablet/tablet_capabilities.dart';
import '../chat/render/diff_view.dart';
import '../chat/render/split_diff_view.dart';
import '../common/app_sheet.dart';
import '../common/brief_notice.dart';
import '../common/m3e_components.dart';
import '../common/pressable.dart';
import '../projects/project_folder_sheet.dart';
import '../settings/long_term_memory_page.dart';
import '../stylus/annotate_canvas_page.dart';
import '../terminal/terminal_page.dart';
import '../theme/theme.dart';

/// Clean Codex-style 3-tab right-side Workspace Panel for Workspace Pilot (Xiaomi Pad 8 Pro & tablets).
///
/// Mirrors OpenAI Codex's minimalist productivity dock with strict Material 3 Expressive craft:
/// 1. [WorkbenchMode.diff] — Side-by-Side Diff review with inline highlights & hunk actions
/// 2. [WorkbenchMode.terminal] — Embedded local terminal beside the active thread
/// 3. [WorkbenchMode.ops] — Clean 5 Zero-Config Built-in Skills Hub (1-tap launch, zero settings clutter)
class WorkbenchDock extends ConsumerWidget {
  const WorkbenchDock({
    super.key,
    this.sessionId,
    this.opsBuilder,
    this.onSendPromptToChat,
    this.onCollapse,
    this.embeddedSheet = false,
  });

  final String? sessionId;

  /// Optional legacy builder override (unused in default Codex Skills Hub).
  final WidgetBuilder? opsBuilder;

  /// Forwards a skill launch prompt, diff comment, or Focus Pen annotation back to chat.
  final ValueChanged<String>? onSendPromptToChat;

  /// Optional collapse override (clears no-session dock pin in [HomeShell] as well).
  final VoidCallback? onCollapse;

  /// True when hosted inside a mobile bottom sheet (e.g. Pixel 11 Pro compact layout):
  /// omits redundant top SafeArea & tablet stylus icons for clean one-handed ergonomics.
  final bool embeddedSheet;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wb = ref.watch(workbenchProvider);
    final caps = ref.watch(tabletCapabilitiesProvider);
    final tokens = WorkbenchTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');

    // Normalize legacy/hidden modes cleanly onto the 4 Codex tabs.
    final activeTab = switch (wb.mode) {
      WorkbenchMode.project => WorkbenchMode.project,
      WorkbenchMode.diff => WorkbenchMode.diff,
      WorkbenchMode.terminal => WorkbenchMode.terminal,
      _ => WorkbenchMode.ops,
    };

    final topBar = Container(
      height: 52,
      padding: EdgeInsets.symmetric(horizontal: embeddedSheet ? 14 : 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: tokens.splitterRest, width: 0.75)),
      ),
      child: Row(
        children: [
          Expanded(
            child: M3ExpressiveButtonGroup<WorkbenchMode>(
              expand: true,
              compact: true,
              height: embeddedSheet ? 38 : 34,
              selected: activeTab,
              onSelected: (mode) => ref.read(workbenchProvider.notifier).selectMode(mode),
              items: [
                M3ExpressiveGroupItem(
                  value: WorkbenchMode.project,
                  icon: Icons.folder_outlined,
                  label: isZh ? '项目' : 'Files',
                ),
                M3ExpressiveGroupItem(
                  value: WorkbenchMode.diff,
                  icon: Icons.difference_outlined,
                  label: isZh ? '改动' : 'Diff',
                ),
                M3ExpressiveGroupItem(
                  value: WorkbenchMode.terminal,
                  icon: Icons.terminal_rounded,
                  label: isZh ? '终端' : 'Term',
                ),
                M3ExpressiveGroupItem(
                  value: WorkbenchMode.ops,
                  icon: Icons.auto_awesome_rounded,
                  label: isZh ? '技能' : 'Skills',
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (!embeddedSheet && (caps.isXiaomiPad8Pro || caps.hasExternalDisplay))
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '${caps.currentRefreshRate.round()}Hz',
                  style: AppType.mono(size: 10, weight: FontWeight.w600).copyWith(color: scheme.primary),
                ),
              ),
            ),
          if (!embeddedSheet)
            IconButton(
              tooltip: isZh ? 'Focus Pen Pro 截图标注' : 'Focus Pen Annotate',
              style: IconButton.styleFrom(
                minimumSize: const Size(34, 34),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: EdgeInsets.zero,
              ),
              constraints: const BoxConstraints.tightFor(width: 34, height: 34),
              iconSize: 18,
              onPressed: () => _openAnnotate(context),
              icon: Icon(Icons.draw_rounded, color: scheme.onSurfaceVariant),
            ),
          IconButton(
            tooltip: embeddedSheet
                ? (isZh ? '关闭' : 'Close')
                : (isZh ? '收起工作台' : 'Collapse panel'),
            style: IconButton.styleFrom(
              minimumSize: const Size(34, 34),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: EdgeInsets.zero,
            ),
            constraints: const BoxConstraints.tightFor(width: 34, height: 34),
            iconSize: 18,
            onPressed: () {
              if (onCollapse != null) {
                onCollapse!();
              } else {
                unawaited(ref.read(layoutPrefsProvider.notifier).setPanelOpen(false));
              }
            },
            icon: Icon(
              embeddedSheet ? Icons.close_rounded : Icons.close_fullscreen_rounded,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );

    final reduced = AppMotion.reduced(context);
    final Widget tabBody = switch (activeTab) {
      WorkbenchMode.project => KeyedSubtree(
        key: const ValueKey('wb-tab-project'),
        child: _ProjectWorkspacePane(sessionId: sessionId, onSendPrompt: onSendPromptToChat),
      ),
      WorkbenchMode.diff => KeyedSubtree(
        key: const ValueKey('wb-tab-diff'),
        child: _DockedDiffPane(
          sessionId: sessionId,
          onSendPrompt: onSendPromptToChat,
        ),
      ),
      WorkbenchMode.terminal => KeyedSubtree(
        key: ValueKey('wb-tab-term-${sessionId ?? 'empty'}'),
        child: sessionId != null
            ? TerminalPage(
                key: ValueKey('docked-terminal-$sessionId'),
                sessionId: sessionId!,
              )
            : _EmptyPanelNotice(
                shape: M3ShapeKind.cookie4Sided,
                icon: Icons.terminal_rounded,
                title: isZh ? '开启对话后即可并排使用终端' : 'Terminal attaches to active thread',
                subtitle: isZh
                    ? '发送首条消息进入工作区后，可在此实时查看视频渲染、文档导出与脚本输出。'
                    : 'Send your first message to attach a live local terminal right beside the thread.',
                actionLabel: isZh ? '浏览 5 大开箱技能' : 'Browse built-in skills',
                onAction: () => ref.read(workbenchProvider.notifier).selectMode(WorkbenchMode.ops),
              ),
      ),
      _ => KeyedSubtree(
        key: const ValueKey('wb-tab-skills'),
        child: _BuiltInSkillsHub(
          onLaunchSkill: (prompt) => onSendPromptToChat?.call(prompt),
        ),
      ),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (embeddedSheet) topBar else SafeArea(bottom: false, child: topBar),
        Expanded(
          child: AnimatedSwitcher(
            duration: reduced ? Duration.zero : AppMotion.expressiveDefaultSpatialCurve.duration,
            reverseDuration: reduced ? Duration.zero : AppMotion.quick,
            switchInCurve: reduced ? Curves.linear : AppMotion.expressiveDefaultSpatialCurve,
            switchOutCurve: reduced ? Curves.linear : AppMotion.expressiveFastEffectsCurve,
            transitionBuilder: (child, anim) {
              if (reduced) return child;
              final fade = CurvedAnimation(parent: anim, curve: AppMotion.expressiveDefaultEffectsCurve);
              final slide = Tween<Offset>(begin: const Offset(0.03, 0), end: Offset.zero).animate(anim);
              return FadeTransition(
                opacity: fade,
                child: SlideTransition(position: slide, child: child),
              );
            },
            child: tabBody,
          ),
        ),
      ],
    );
  }

  Future<void> _openAnnotate(BuildContext context, {Uint8List? frameBytes}) async {
    final result = await AnnotateCanvasPage.open(context, backgroundImageBytes: frameBytes);
    if (result == null) return;
    onSendPromptToChat?.call(result.toAgentPrompt());
  }
}

/// Clean Material 3 Expressive showcase of the 5 zero-config flagship skills.
/// Zero API forms, zero engine configuration jargon — tap any card to run immediately.
class _BuiltInSkillsHub extends StatelessWidget {
  const _BuiltInSkillsHub({required this.onLaunchSkill});

  final ValueChanged<String> onLaunchSkill;

  @override
  Widget build(BuildContext context) {
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final m3eType = M3ExpressiveTypography.of(context);

    final skills = [
      (
        shape: M3ShapeKind.softBurst,
        icon: Icons.movie_creation_outlined,
        tint: dark ? WorkspacePilotPalette.duskLift : WorkspacePilotPalette.dusk,
        title: isZh ? '纯代码做视频' : 'Pure-code video',
        command: '/pure-code-video',
        desc: isZh ? '用代码生成 1080p60 动态视频并自动帧质检' : 'Generate 1080p60 animated videos with visual QA',
        prompt: isZh
            ? '/pure-code-video 帮我制作一段 15 秒 1080p60 科技产品展示短视频并输出质检图。'
            : '/pure-code-video Create a 15-second 1080p60 product showcase video with QA sheet.',
      ),
      (
        shape: M3ShapeKind.cookie7Sided,
        icon: Icons.auto_awesome_outlined,
        tint: WorkspacePilotColors.of(context).info,
        title: isZh ? '写提示词生图' : 'AI image studio',
        command: '/ai-image-prompt',
        desc: isZh ? '构思导演级提示词并调用 ChatGPT 高清出图' : 'Craft prompts and generate HD images',
        prompt: isZh
            ? '/ai-image-prompt 帮我构思导演级摄影提示词并生成一张高清 16:9 视觉海报。'
            : '/ai-image-prompt Craft a director-grade prompt and generate an HD 16:9 hero visual.',
      ),
      (
        shape: M3ShapeKind.clover4Leaf,
        icon: Icons.description_outlined,
        tint: WorkspacePilotColors.of(context).warning,
        title: isZh ? 'Word 正式文档' : 'Word document (.docx)',
        command: '/docx',
        desc: isZh ? '香港繁體 + PingFang HK 一键排版输出 .docx' : 'Build polished .docx reports natively',
        prompt: isZh
            ? '/docx 帮我用香港繁體与 PingFang HK 生成一份正式商业项目方案 Word 文档。'
            : '/docx Create a polished business proposal Word document ready to share.',
      ),
      (
        shape: M3ShapeKind.cookie4Sided,
        icon: Icons.table_chart_outlined,
        tint: WorkspacePilotColors.of(context).success,
        title: isZh ? 'Excel 智能表格' : 'Excel workbook (.xlsx)',
        command: '/xlsx',
        desc: isZh ? '带自动公式、汇总与专业样式的 .xlsx 工作簿' : 'Create formula-driven .xlsx sheets',
        prompt: isZh
            ? '/xlsx 帮我生成一份带自动汇总公式与专业排版的季度财务分析 Excel 表格。'
            : '/xlsx Build a quarterly financial workbook with live formulas and clean styling.',
      ),
      (
        shape: M3ShapeKind.pentagon,
        icon: Icons.slideshow_outlined,
        tint: scheme.primary,
        title: isZh ? 'PPT 演示文稿' : 'PowerPoint deck (.pptx)',
        command: '/pptx',
        desc: isZh ? '一键生成多页商业汇报并逐页质检' : 'Design multi-slide decks with automatic visual review',
        prompt: isZh
            ? '/pptx 帮我用香港繁體与 PingFang HK 生成一份 6 页商业汇报 PPT 并输出质检图。'
            : '/pptx Create a 6-slide executive deck and inspect every slide.',
      ),
    ];

    return ListView(
      padding: EdgeInsets.fromLTRB(14, 14, 14, 24 + MediaQuery.paddingOf(context).bottom),
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isZh ? '开箱即用技能' : 'Built-in Skills',
                      style: m3eType.titleMediumEmphasized,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isZh ? '已内置完成，点按任意卡片即可直接调用' : 'Zero setup required — tap any skill to run',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: ShapeDecoration(color: scheme.primaryContainer, shape: const StadiumBorder()),
                child: Text(
                  isZh ? '5 项就绪' : '5 Ready',
                  style: m3eType.labelSmallEmphasized.copyWith(color: scheme.onPrimaryContainer),
                ),
              ),
            ],
          ),
        ),
        for (final skill in skills) ...[
          _ExpressiveSkillCard(
            shapeKind: skill.shape,
            icon: skill.icon,
            tint: skill.tint,
            title: skill.title,
            command: skill.command,
            description: skill.desc,
            actionLabel: isZh ? '调用' : 'Run',
            onTap: () => onLaunchSkill(skill.prompt),
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
  }
}

class _ExpressiveSkillCard extends StatefulWidget {
  const _ExpressiveSkillCard({
    required this.shapeKind,
    required this.icon,
    required this.tint,
    required this.title,
    required this.command,
    required this.description,
    required this.actionLabel,
    required this.onTap,
  });

  final M3ShapeKind shapeKind;
  final IconData icon;
  final Color tint;
  final String title;
  final String command;
  final String description;
  final String actionLabel;
  final VoidCallback onTap;

  @override
  State<_ExpressiveSkillCard> createState() => _ExpressiveSkillCardState();
}

class _ExpressiveSkillCardState extends State<_ExpressiveSkillCard> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final reduced = AppMotion.reduced(context);
    final duration = reduced ? Duration.zero : AppMotion.expressiveFastSpatialCurve.duration;
    final curve = reduced ? Curves.linear : AppMotion.expressiveFastSpatialCurve;

    return Listener(
      onPointerDown: (_) => setState(() => _pressed = true),
      onPointerUp: (_) => setState(() => _pressed = false),
      onPointerCancel: (_) => setState(() => _pressed = false),
      child: Pressable(
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: _pressed ? 1.0 : 0.0),
          duration: duration,
          curve: curve,
          builder: (context, t, _) {
            final clamped = t.clamp(0.0, 1.0);
            final radius = AppShape.lg + (AppShape.sm - AppShape.lg) * clamped;
            final shape = AppShape.outlined(
              Color.lerp(
                scheme.outlineVariant.withValues(alpha: dark ? 0.45 : 0.6),
                scheme.primary.withValues(alpha: 0.45),
                clamped,
              )!,
              radius: radius,
              width: 0.75,
            );
            return Material(
              color: dark ? scheme.surfaceContainerHigh : scheme.surfaceContainerLow,
              shape: shape,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: widget.onTap,
                customBorder: shape,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: [
                      DecoratedBox(
                        decoration: ShapeDecoration(
                          color: widget.tint.withValues(alpha: dark ? 0.24 : 0.16),
                          shape: M3ExpressiveShapeBorder(
                            kind: widget.shapeKind,
                            rotationRadians: reduced ? 0.0 : 0.30 * t,
                          ),
                        ),
                        child: SizedBox.square(
                          dimension: 40,
                          child: Icon(widget.icon, size: 20, color: widget.tint),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 2,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  widget.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: M3ExpressiveTypography.of(context).titleSmallEmphasized,
                                ),
                                Text(
                                  widget.command,
                                  style: AppType.mono(size: 10.5).copyWith(
                                    color: dark ? Color.lerp(scheme.primary, Colors.white, 0.48)! : scheme.primary,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              widget.description,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: ShapeDecoration(
                          color: scheme.primaryContainer,
                          shape: const StadiumBorder(),
                        ),
                        child: Text(
                          widget.actionLabel,
                          style: M3ExpressiveTypography.of(context).labelSmallEmphasized.copyWith(
                            color: scheme.onPrimaryContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _EmptyPanelNotice extends StatelessWidget {
  const _EmptyPanelNotice({
    required this.shape,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.actionLabel,
    required this.onAction,
  });

  final M3ShapeKind shape;
  final IconData icon;
  final String title;
  final String subtitle;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DecoratedBox(
              decoration: ShapeDecoration(
                color: scheme.surfaceContainerLowest,
                shape: M3ExpressiveShapeBorder(
                  kind: shape,
                  side: BorderSide(color: scheme.primary.withValues(alpha: 0.24), width: 1.0),
                ),
              ),
              child: SizedBox.square(
                dimension: 56,
                child: Icon(icon, size: 28, color: scheme.primary),
              ),
            ),
            const SizedBox(height: 14),
            Text(title, style: M3ExpressiveTypography.of(context).titleSmallEmphasized, textAlign: TextAlign.center),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            FilledButton.tonalIcon(
              onPressed: onAction,
              icon: const Icon(Icons.auto_awesome_rounded, size: 16),
              label: Text(actionLabel),
            ),
          ],
        ),
      ),
    );
  }
}

class _DockedDiffPane extends ConsumerWidget {
  const _DockedDiffPane({this.sessionId, this.onSendPrompt});

  final String? sessionId;
  final ValueChanged<String>? onSendPrompt;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final wb = ref.watch(workbenchProvider);
    final extracted = sessionId == null ? null : _extractLatestSessionDiff(ref, sessionId!);
    final title = wb.activeDiffTitle ?? extracted?.$1 ?? (isZh ? '当前改动' : 'Current Changes');
    final diffText = wb.activeDiffText ?? extracted?.$2;

    if (diffText == null || diffText.trim().isEmpty) {
      return _EmptyPanelNotice(
        shape: M3ShapeKind.cookie7Sided,
        icon: Icons.difference_outlined,
        title: isZh ? '暂无代码改动' : 'No file changes yet',
        subtitle: isZh
            ? '当 Workspace Pilot 修改项目代码或生成文件时，此处会自动以双栏对比展示改动并支持逐段接受/回滚。'
            : 'Code edits and generated diffs from Workspace Pilot will appear side-by-side here.',
        actionLabel: isZh ? '查看 5 大开箱技能' : 'Open built-in skills',
        onAction: () => ref.read(workbenchProvider.notifier).selectMode(WorkbenchMode.ops),
      );
    }

    return Padding(
      padding: const EdgeInsets.all(12),
      child: SplitDiffView(
        title: title,
        diffText: diffText,
        acceptedHunks: wb.acceptedHunks,
        revertedHunks: wb.revertedHunks,
        onAcceptHunk: (hunk) => ref.read(workbenchProvider.notifier).markHunkAccepted(hunk.index),
        onRevertHunk: (hunk) {
          ref.read(workbenchProvider.notifier).markHunkReverted(hunk.index);
          onSendPrompt?.call('请回滚 `$title` 中第 ${hunk.index + 1} 段改动（${hunk.header}），恢复修改前的代码。');
        },
        onCommentHunk: (hunk) {
          onSendPrompt?.call('请针对 `$title` 第 ${hunk.index + 1} 段改动（${hunk.header}）进行代码审查与优化建议。');
        },
      ),
    );
  }

  (String, String)? _extractLatestSessionDiff(WidgetRef ref, String sid) {
    final items = ref.watch(chatProvider(sid).select((s) => s.items));
      for (final item in items.reversed) {
      if (item is ToolChatItem) {
        final result = item.resultText;
        if (result.trim().isNotEmpty && looksLikeUnifiedDiff(result)) {
          String label = item.name;
          try {
            final parsed = jsonDecode(item.arguments);
            if (parsed is Map) {
              final path = parsed['path'] ?? parsed['file_path'];
              if (path is String && path.trim().isNotEmpty) label = path.trim();
            }
          } catch (_) {}
          return (label, result);
        }
      }
    }
    return null;
  }
}

/// Codex-style local project folder inspector (`inputs/`, `outputs/`, `.workspace-pilot/PROJECT_MEMORY.md`,
/// `.workspace-pilot/TASK_LEDGER.md`) with Parity across Android Phone bottom sheet and Tablet right dock.
class _ProjectWorkspacePane extends ConsumerStatefulWidget {
  const _ProjectWorkspacePane({this.sessionId, this.onSendPrompt});

  final String? sessionId;
  final ValueChanged<String>? onSendPrompt;

  @override
  ConsumerState<_ProjectWorkspacePane> createState() => _ProjectWorkspacePaneState();
}

class _ProjectWorkspacePaneState extends ConsumerState<_ProjectWorkspacePane> {
  final _service = ProjectWorkspaceService.shared;
  ProjectMemorySnapshot? _snapshot;
  bool _loading = true;
  String? _lastGuestPath;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final ws = ref.read(selectedWorkspaceProvider);
    final guestPath = ws?.path;
    _lastGuestPath = guestPath;
    if (guestPath == null || guestPath.isEmpty) {
      if (mounted) {
        setState(() {
          _snapshot = null;
          _loading = false;
        });
      }
      return;
    }
    final hostPath = await _service.resolveHostPathFromGuest(guestPath);
    if (hostPath == null) {
      if (mounted) {
        setState(() {
          _snapshot = null;
          _loading = false;
        });
      }
      return;
    }
    final snap = await _service.loadSnapshot(hostPath);
    if (mounted) {
      setState(() {
        _snapshot = snap;
        _loading = false;
      });
    }
  }

  Future<void> _editMarkdown({required String title, required String initial, required Future<void> Function(String) onSave}) async {
    final ctrl = TextEditingController(text: initial);
    final saved = await showAppSheet<String>(
      context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewInsetsOf(ctx).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(title, style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: TextField(
                  controller: ctrl,
                  maxLines: null,
                  style: AppType.mono(size: 12),
                  decoration: const InputDecoration(border: OutlineInputBorder()),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(ctrl.text),
                child: Text(ctx.l10n.viewProjectSaveMarkdown),
              ),
            ],
          ),
        ),
      ),
    );
    ctrl.dispose();
    if (saved != null) {
      await onSave(saved);
      await _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final scheme = Theme.of(context).colorScheme;
    final ws = ref.watch(selectedWorkspaceProvider);
    if (ws?.path != _lastGuestPath) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_refresh());
      });
    }

    if (_loading) {
      return const Center(child: M3ExpressiveLoadingIndicator(size: 28, contained: false));
    }

    final snap = _snapshot;
    if (snap == null) {
      return _EmptyPanelNotice(
        shape: M3ShapeKind.clover4Leaf,
        icon: Icons.create_new_folder_outlined,
        title: isZh ? '尚未选定项目文件夹' : 'No project folder active',
        subtitle: isZh
            ? '像 Codex 一样在本地新建独立项目文件夹，自动维护项目记忆与任务账本，防止长链路遗忘与前后矛盾。'
            : 'Create a dedicated local project folder with persistent memory & task ledger to prevent long-chain drift.',
        actionLabel: isZh ? '新建 / 选择项目' : 'Create / Switch Project',
        onAction: () => unawaited(showProjectFolderSheet(context, onInsertPrompt: widget.onSendPrompt)),
      );
    }

    return ListView(
      padding: EdgeInsets.fromLTRB(14, 12, 14, 24 + MediaQuery.paddingOf(context).bottom),
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    snap.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: M3ExpressiveTypography.of(context).titleMediumEmphasized,
                  ),
                  Text(
                    snap.hostPath,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppType.mono(size: 11).copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: isZh ? '刷新' : 'Refresh',
              icon: const Icon(Icons.refresh_rounded, size: 18),
              onPressed: () => unawaited(_refresh()),
            ),
            IconButton(
              tooltip: isZh ? '切换/新建项目' : 'Switch/New project',
              icon: const Icon(Icons.folder_open_outlined, size: 18),
              onPressed: () => unawaited(showProjectFolderSheet(context, onInsertPrompt: widget.onSendPrompt)),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Card(
          margin: EdgeInsets.zero,
          elevation: 0,
          color: scheme.surfaceContainerLow,
          child: ListTile(
            dense: true,
            leading: Icon(Icons.psychology_outlined, color: scheme.primary),
            title: Text(isZh ? '项目总记忆 (MEMORY.md)' : 'Project Memory (MEMORY.md)',
                maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              snap.memoryMd.trim().isEmpty ? (isZh ? '点击编辑已确认事实与关键数字' : 'Tap to add facts') : snap.memoryMd.trim(),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: AppType.mono(size: 11).copyWith(color: scheme.onSurfaceVariant),
            ),
            onTap: () => unawaited(_editMarkdown(
              title: context.l10n.viewProjectEditMemoryTitle,
              initial: snap.memoryMd,
              onSave: (txt) => _service.saveMemory(projectHostPath: snap.hostPath, content: txt),
            )),
          ),
        ),
        const SizedBox(height: 8),
        Card(
          margin: EdgeInsets.zero,
          elevation: 0,
          color: scheme.surfaceContainerLow,
          child: ListTile(
            dense: true,
            leading: Icon(Icons.sync_alt_rounded, color: scheme.primary),
            title: Text(isZh ? '跨对话自动交接 (.workspace-pilot/HANDOFF.md)' : 'Auto Handoff (.workspace-pilot/HANDOFF.md)',
                maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              snap.handoffMd.trim().isEmpty
                  ? (isZh ? '每轮任务结束自动更新交接摘要' : 'Updated automatically after each turn')
                  : snap.handoffMd.trim(),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: AppType.mono(size: 11).copyWith(color: scheme.onSurfaceVariant),
            ),
            onTap: () => unawaited(_editMarkdown(
              title: isZh ? '编辑跨对话交接 (.workspace-pilot/HANDOFF.md)' : 'Edit Handoff (.workspace-pilot/HANDOFF.md)',
              initial: snap.handoffMd,
              onSave: (txt) => _service.saveHandoff(projectHostPath: snap.hostPath, content: txt),
            )),
          ),
        ),
        const SizedBox(height: 8),
        Card(
          margin: EdgeInsets.zero,
          elevation: 0,
          color: scheme.surfaceContainerLow,
          child: ListTile(
            dense: true,
            leading: Icon(Icons.auto_awesome_rounded, color: scheme.primary),
            title: Text(isZh ? '长期记忆与定期复盘' : 'Long-Term Memory & Review',
                maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              isZh ? '查看/编辑全局偏好与触发立即复盘总结' : 'View global preferences & run review now',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const LongTermMemoryPage()),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Card(
          margin: EdgeInsets.zero,
          elevation: 0,
          color: scheme.surfaceContainerLow,
          child: ListTile(
            dense: true,
            leading: Icon(Icons.checklist_rounded, color: scheme.primary),
            title: Text(isZh ? '任务进度账本 (.workspace-pilot/TASK_LEDGER.md)' : 'Task Ledger (.workspace-pilot/TASK_LEDGER.md)',
                maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              snap.ledgerMd.trim().isEmpty ? (isZh ? '点击记录步骤清单' : 'Tap to edit checklist') : snap.ledgerMd.trim(),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: AppType.mono(size: 11).copyWith(color: scheme.onSurfaceVariant),
            ),
            onTap: () => unawaited(_editMarkdown(
              title: context.l10n.viewProjectEditLedgerTitle,
              initial: snap.ledgerMd,
              onSave: (txt) => _service.saveLedger(projectHostPath: snap.hostPath, content: txt),
            )),
          ),
        ),
        if (widget.sessionId case final sid?) ...[
          const SizedBox(height: 8),
          Card(
            margin: EdgeInsets.zero,
            elevation: 0,
            color: scheme.surfaceContainerLow,
            child: ListTile(
              dense: true,
              leading: Icon(Icons.auto_fix_high_rounded, color: scheme.primary),
              title: Text(context.l10n.viewCompactMemoryButton, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                context.l10n.viewCompactMemorySubtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
              onTap: () async {
                final l10n = context.l10n;
                final messenger = ScaffoldMessenger.maybeOf(context);
                final ok = await ref.read(chatProvider(sid).notifier).compactContextNow();
                if (!context.mounted) return;
                messenger?.showBriefNotice(ok ? l10n.viewCompactMemoryDone : l10n.viewCompactMemoryBusy);
              },
            ),
          ),
        ],
        const SizedBox(height: 12),
        Text(
          isZh ? '项目文件（${snap.files.length}）' : 'Project Files (${snap.files.length})',
          style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 6),
        for (final entry in snap.files)
          ListTile(
            dense: true,
            visualDensity: VisualDensity.compact,
            contentPadding: const EdgeInsets.symmetric(horizontal: 6),
            leading: Icon(entry.isDir ? Icons.folder_outlined : Icons.insert_drive_file_outlined, size: 18),
            title: Text(entry.relativePath, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppType.mono(size: 12)),
            trailing: entry.isDir
                ? null
                : Text(
                    entry.bytes >= 1024 ? '${(entry.bytes / 1024).toStringAsFixed(1)} KB' : '${entry.bytes} B',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
            onTap: entry.isDir
                ? null
                : () => widget.onSendPrompt?.call('请读取当前项目中的 `${entry.relativePath}` 并结合 `.workspace-pilot/PROJECT_MEMORY.md` 帮我核对处理。'),
          ),
      ],
    );
  }
}
