// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../links/app_links.dart';
import '../../pets/overlay_channel.dart' show petOverlayChannelProvider;
import '../../pets/pet_overlay_bridge.dart';
import '../../state/adaptive_layout_state.dart';
import '../../state/android_features.dart';
import '../../state/chat_state.dart' show chatProvider;
import '../../state/composer_insert.dart' show ComposerInsert, composerInsertProvider;
import '../../state/drawer_view_state.dart' show drawerSelectionProvider;
import '../../state/local_only_mode.dart';
import '../../state/openai_relay_setup.dart';
import '../../state/quick_panel_state.dart';
import '../../state/sessions_state.dart' show currentSessionProvider, sessionsProvider;
import '../../state/workbench_state.dart';
import '../../tablet/tablet_capabilities.dart';
import '../bots/bot_alerts.dart';
import '../chat/chat_screen.dart';
import '../chat/composer_toast.dart' show composerToastGap;
import '../common/app_sheet.dart';
import '../engine/engine_screen.dart';
import '../engine/reset_outcome.dart';
import '../features/all_features_page.dart';
import '../forum/forum_link_host.dart';
import '../notify/background_net_host.dart';
import '../notify/background_pause_host.dart';
import '../notify/chat_alert_host.dart';
import '../notify/voice_model_host.dart';
import '../plugins/plugins_screen.dart';
import '../pets/pet_settings_page.dart';
import '../phone/phone_stop_watcher.dart';
import '../phone/system_actions_host.dart';
import '../remote/host_switcher.dart' show showHostSheet;
import '../remote/remote_screen.dart';
import '../safe_mode/safe_mode_notice_listener.dart';
import '../ops/ops_cockpit_view.dart';
import '../settings/search/settings_search_page.dart';
import '../settings/settings_screen.dart';
import '../share_code/share_code_host.dart';
import '../stylus/annotate_canvas_page.dart';
import '../tavern/tavern_intake.dart';
import '../star/star_prompt_host.dart';
import '../theme/theme.dart';
import '../update/update_launch_check.dart';
import '../wallpaper/wallpaper_backdrop.dart';
import '../web/workspace_pilot_web_launcher.dart';
import '../workbench/drag_drop_overlay.dart';
import '../workbench/workbench_dock.dart';
import 'adaptive/adaptive_layout.dart';
import 'adaptive/adaptive_rail.dart';
import 'adaptive/adaptive_scaffold.dart';
import 'command_palette.dart';
import 'drawer_drag.dart';
import 'quick_panel.dart';
import 'session_search_page.dart' show showSessionSearch;
import 'sessions_drawer.dart';
import 'shortcuts/tablet_shortcuts.dart';
import 'system_entry_host.dart';

/// Home: the chat screen, with the sessions drawer pulled over it from the left.
///
/// The drawer is driven by one [AnimationController] that a swipe moves
/// continuously (right to open, left to push back, same finger), so the drawer
/// follows the hand instead of playing a canned animation. Only the overlay
/// rebuilds per frame; the chat underneath never does.
///
/// From 840dp wide ([AdaptiveLayout]) the list stays on screen as a rail or a
/// sidebar and 对话详情 is a column beside the chat; ≡ then folds and unfolds
/// the list, and the drawer is only pulled over when the sidebar doesn't fit.
///
/// A left swipe pulls [QuickPanel] over from the right the same way, wherever
/// the drawer's swipe works and what's under the finger has no horizontal drag
/// of its own. Each panel keeps the finger that moved it: neither becomes the
/// other mid-gesture, and open, one covers the chat and the other's swipe.
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key, this.chatBuilder, this.initiallyOpen = false});

  /// Replaces [ChatScreen] (widget tests use a stand-in).
  @visibleForTesting
  final Widget Function(VoidCallback openDrawer)? chatBuilder;

  /// Starts with the drawer fully open (goldens).
  @visibleForTesting
  final bool initiallyOpen;

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> with TickerProviderStateMixin, WidgetsBindingObserver {
  static const _appChannel = MethodChannel('workspace_pilot/app');

  late final AnimationController _drawer = AnimationController(
    vsync: this,
    duration: AppMotion.emphasized,
    value: widget.initiallyOpen ? 1 : 0,
  );

  late final AnimationController _quickPanel = AnimationController(vsync: this, duration: AppMotion.emphasized);
  AnimationController? _predictiveBackSide;
  String? _lastHandoffKey;

  /// Mirrors "drawer at all open" so PopScope rebuilds only on the 0 ↔ >0 edge.
  late bool _open = widget.initiallyOpen;

  /// The same for [_quickPanel].
  bool _quickPanelOpen = false;

  /// Explicitly pinned right Workbench Dock when no conversation is open yet
  /// (`sessionId == null`). Set by [_toggleWorkbench] / [_openWorkbenchTab];
  /// cleared by [_collapseWorkbench] or toggling off again.
  bool _workbenchPinnedWithoutSession = false;

  /// The pulled-over drawer's identity bar height: its notices stand above it.
  final _identityBar = ValueNotifier<double>(0);

  /// 「宠物设置」 from the floating pet's menu (every tap, not deduplicated).
  StreamSubscription<void>? _petSettings;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _drawer.addListener(() {
      final open = _drawer.value > 0;
      if (open != _open) setState(() => _open = open);
    });
    _quickPanel.addListener(() {
      final open = _quickPanel.value > 0;
      if (open != _quickPanelOpen) setState(() => _quickPanelOpen = open);
    });
    _petSettings = ref.read(petOverlayChannelProvider).settingsRequests.listen((_) {
      if (mounted) unawaited(PetSettingsPage.open(context));
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_petSettings?.cancel());
    _drawer.dispose();
    _quickPanel.dispose();
    _identityBar.dispose();
    super.dispose();
  }

  // Android 14-17 Predictive Back on mobile Drawer / QuickPanel: finger drags
  // peel the active overlay panel back in real time before committing close.
  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent || !(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    final active = _drawer.value > 0.1
        ? _drawer
        : _quickPanel.value > 0.1
        ? _quickPanel
        : null;
    if (active == null) return false;
    _predictiveBackSide = active;
    active.value = (1.0 - backEvent.progress * 0.48).clamp(0.0, 1.0);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    final active = _predictiveBackSide;
    if (active == null) return;
    active.value = (1.0 - backEvent.progress * 0.48).clamp(0.0, 1.0);
  }

  @override
  void handleCancelBackGesture() {
    final active = _predictiveBackSide;
    _predictiveBackSide = null;
    if (active != null && mounted) _slideOpen(active);
  }

  @override
  void handleCommitBackGesture() {
    final active = _predictiveBackSide;
    _predictiveBackSide = null;
    if (active != null && mounted) _slideClosed(active);
  }

  void _syncHandoffSession(String? sessionId, String? title) {
    final key = '${sessionId ?? ''}|${title ?? ''}';
    if (key == _lastHandoffKey) return;
    _lastHandoffKey = key;
    if (defaultTargetPlatform != TargetPlatform.android) return;
    unawaited(
      _appChannel
          .invokeMethod<void>('setHandoffSession', {'sessionId': sessionId, 'title': title})
          .catchError((_) {}),
    );
  }

  /// 320 of list, plus the cutout or navigation bar it covers on a phone on
  /// its side (the drawer's content keeps clear of it), like the sidebar.
  double _drawerWidth(BuildContext context) => math.min(
    AdaptiveMetrics.sidebarWidth + MediaQuery.paddingOf(context).left,
    MediaQuery.sizeOf(context).width - 56,
  );

  /// [QuickPanel.width], plus what it covers on a phone on its side.
  double _quickPanelWidth(BuildContext context) => math.min(
    (ref.read(currentSessionProvider) == null ? QuickPanel.width : QuickPanel.conversationWidth) +
        MediaQuery.paddingOf(context).right,
    MediaQuery.sizeOf(context).width - 56,
  );

  void _slideOpen(AnimationController side) {
    FocusManager.instance.primaryFocus?.unfocus();
    final reduced = AppMotion.reduced(context);
    side.animateTo(
      1,
      curve: reduced ? Curves.linear : AppMotion.expressiveDefaultSpatialCurve,
      duration: reduced ? Duration.zero : AppMotion.expressiveDefaultSpatialCurve.duration,
    );
  }

  void _slideClosed(AnimationController side) {
    FocusManager.instance.primaryFocus?.unfocus();
    final reduced = AppMotion.reduced(context);
    side.animateBack(
      0,
      curve: reduced ? Curves.linear : AppMotion.expressiveFastEffectsCurve,
      duration: reduced ? Duration.zero : AppMotion.standard,
    );
  }

  void _openDrawer() => _slideOpen(_drawer);

  void _closeDrawer() => _slideClosed(_drawer);

  void _closeQuickPanel() => _slideClosed(_quickPanel);

  void _revealChat(bool animate) {
    for (final side in [_drawer, _quickPanel]) {
      if (side.value == 0) continue;
      if (animate) {
        _slideClosed(side);
      } else {
        side.value = 0;
      }
    }
  }

  /// The columns as last built; what ≡ does depends on them.
  AdaptiveLayout _layout = const AdaptiveLayout.compact();

  /// ≡ (the header's, or the rail's): pull the drawer over, or fold / unfold
  /// the sidebar of a wide window.
  void _onMenu() {
    final prefs = ref.read(layoutPrefsProvider.notifier);
    switch (_layout.menuAction) {
      case MenuAction.overlay:
        _openDrawer();
      case MenuAction.expand:
        prefs.setSidebarOpen(true);
      case MenuAction.collapse:
        prefs.setSidebarOpen(false);
    }
  }

  Future<void> _search() async {
    final sessionId = await showSessionSearch(context);
    if (sessionId == null || !mounted) return;
    ref.read(currentSessionProvider.notifier).select(sessionId);
  }

  void _openCommandPalette() {
    final mod = primaryModifierLabel;
    unawaited(
      showCommandPalette(
        context,
        commands: [
          PaletteCommand(
            id: 'new-chat',
            title: '新建对话',
            category: '工作台',
            icon: Icons.add_comment_outlined,
            shortcut: '$mod+N',
            keywords: 'new chat thread session',
            onRun: () => ref.read(currentSessionProvider.notifier).select(null),
          ),
          PaletteCommand(
            id: 'skill-video',
            title: '纯代码做视频（/pure-code-video）',
            category: '内置技能',
            icon: Icons.movie_creation_outlined,
            keywords: 'video animation pure code remotion 视频',
            onRun: () => _sendPromptToActiveSession(
              '/pure-code-video 帮我制作一段 15 秒 1080p60 科技产品展示短视频并做视觉质检。',
            ),
          ),
          PaletteCommand(
            id: 'skill-image',
            title: '写提示词生图（/ai-image-prompt）',
            category: '内置技能',
            icon: Icons.auto_awesome_outlined,
            keywords: 'image prompt poster chatgpt 生图 海报',
            onRun: () => _sendPromptToActiveSession(
              '/ai-image-prompt 帮我构思导演级光学摄影提示词并生成一张高清 16:9 视觉海报。',
            ),
          ),
          PaletteCommand(
            id: 'skill-pptx',
            title: '生成 Word / Excel / PPT 文档',
            category: '内置技能',
            icon: Icons.description_outlined,
            keywords: 'docx xlsx pptx word excel ppt 办公 文档',
            onRun: () => _sendPromptToActiveSession(
              '/pptx 帮我用香港繁體与 PingFang HK 生成一份 6 页商业汇报 PPT 并输出质检图。',
            ),
          ),
          PaletteCommand(
            id: 'wb-diff',
            title: '右侧工作台 · 改动对比（Diff）',
            category: '工作台',
            icon: Icons.difference_outlined,
            shortcut: '$mod+1',
            keywords: 'diff code review split hunk 改动',
            onRun: () => _openWorkbenchTab(1),
          ),
          PaletteCommand(
            id: 'wb-terminal',
            title: '右侧工作台 · 停靠终端',
            category: '工作台',
            icon: Icons.terminal_rounded,
            shortcut: '$mod+2',
            keywords: 'terminal shell bash 终端',
            onRun: () => _openWorkbenchTab(2),
          ),
          PaletteCommand(
            id: 'wb-skills',
            title: '右侧工作台 · 5 大开箱技能',
            category: '工作台',
            icon: Icons.bolt_rounded,
            shortcut: '$mod+3',
            keywords: 'skills video image office 技能',
            onRun: () => _openWorkbenchTab(4),
          ),
          PaletteCommand(
            id: 'stylus-annotate',
            title: 'Focus Pen Pro 截图标注画布',
            category: '效率工具',
            icon: Icons.draw_rounded,
            shortcut: '$mod+Shift+A',
            keywords: 'stylus pen annotate screenshot draw 标注',
            onRun: _openAnnotateCanvas,
          ),
          PaletteCommand(
            id: 'toggle-sidebar',
            title: '折叠 / 展开左侧会话栏',
            category: '工作台',
            icon: Icons.view_sidebar_outlined,
            shortcut: '$mod+B',
            onRun: _onMenu,
          ),
          PaletteCommand(
            id: 'toggle-workbench',
            title: '折叠 / 展开右侧工作台',
            category: '工作台',
            icon: Icons.vertical_split_outlined,
            shortcut: '$mod+J',
            onRun: _toggleWorkbench,
          ),
          PaletteCommand(
            id: 'shortcuts-sheet',
            title: '查看全部键盘快捷键',
            category: '效率工具',
            icon: Icons.keyboard_rounded,
            shortcut: '$mod+/',
            onRun: () => unawaited(showShortcutCheatSheet(context)),
          ),
          PaletteCommand(
            id: 'open-settings',
            title: '打开设置',
            category: '系统',
            icon: Icons.settings_outlined,
            onRun: () => _openDestination(DrawerDestination.settings),
          ),
        ],
      ),
    );
  }

  void _openMobileWorkbenchPage() {
    if (_open) _closeDrawer();
    final sid = ref.read(currentSessionProvider);
    unawaited(
      showAppSheet<void>(
        context,
        heightFactor: 0.86,
        dismissal: SheetDismissal.drag,
        builder: (ctx) => WorkbenchDock(
          sessionId: sid,
          embeddedSheet: true,
          onSendPromptToChat: (prompt) {
            Navigator.of(ctx).pop();
            _sendPromptToActiveSession(prompt);
          },
          onCollapse: () => Navigator.of(ctx).pop(),
        ),
      ),
    );
  }

  void _toggleWorkbench() {
    final sessionId = ref.read(currentSessionProvider);
    if (!_layout.isExpanded) {
      _openMobileWorkbenchPage();
      return;
    }
    if (sessionId == null) {
      final opening = !_workbenchPinnedWithoutSession;
      if (opening) {
        ref.read(workbenchProvider.notifier).selectMode(WorkbenchMode.ops);
        unawaited(ref.read(layoutPrefsProvider.notifier).setPanelOpen(true));
      }
      setState(() => _workbenchPinnedWithoutSession = opening);
      return;
    }
    unawaited(ref.read(layoutPrefsProvider.notifier).togglePanel());
  }

  void _collapseWorkbench() {
    if (_workbenchPinnedWithoutSession) {
      setState(() => _workbenchPinnedWithoutSession = false);
    }
    if (ref.read(currentSessionProvider) != null) {
      unawaited(ref.read(layoutPrefsProvider.notifier).setPanelOpen(false));
    }
  }

  void _openWorkbenchTab(int index) {
    final modes = WorkbenchMode.values;
    if (index < 0 || index >= modes.length) return;
    ref.read(workbenchProvider.notifier).selectMode(modes[index]);
    if (!_layout.isExpanded) {
      _openMobileWorkbenchPage();
      return;
    }
    if (ref.read(currentSessionProvider) == null && !_workbenchPinnedWithoutSession) {
      setState(() => _workbenchPinnedWithoutSession = true);
    }
    unawaited(ref.read(layoutPrefsProvider.notifier).setPanelOpen(true));
  }

  void _cycleSession(int delta) {
    final sessions = ref.read(sessionsProvider).value;
    if (sessions == null || sessions.isEmpty) return;
    final current = ref.read(currentSessionProvider);
    final idx = current == null ? -1 : sessions.indexWhere((s) => s.sessionId == current);
    final nextIdx = idx < 0 ? 0 : (idx + delta + sessions.length) % sessions.length;
    ref.read(currentSessionProvider.notifier).select(sessions[nextIdx].sessionId);
  }

  Future<void> _openAnnotateCanvas() async {
    final result = await AnnotateCanvasPage.open(context);
    if (result == null || !mounted) return;
    _sendPromptToActiveSession(result.toAgentPrompt());
  }

  void _sendPromptToActiveSession(String prompt) {
    final sid = ref.read(currentSessionProvider);
    if (sid == null) {
      ref.read(composerInsertProvider.notifier).request(ComposerInsert(token: prompt, sessionId: null));
      return;
    }
    unawaited(ref.read(chatProvider(sid).notifier).send(prompt));
  }

  void _handleCrossWindowDrop(CrossWindowDragEvent event) {
    if (!mounted) return;
    final lines = <String>[
      ...event.texts,
      for (final file in event.files) '[跨窗拖入文件] ${file.name} (${file.mimeType}) -> ${file.path}',
    ];
    if (lines.isEmpty) return;
    final summary = lines.join('\n');
    final sid = ref.read(currentSessionProvider);
    if (sid != null) {
      unawaited(ref.read(chatProvider(sid).notifier).send(summary));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已接收 ${event.files.length} 个文件 / ${event.texts.length} 段文本并发送至当前对话')),
      );
    } else {
      unawaited(Clipboard.setData(ClipboardData(text: summary)));
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已接收拖入内容并复制到剪贴板')),
      );
    }
  }

  void _onDragStart(AnimationController side) {
    side.stop();
    FocusManager.instance.primaryFocus?.unfocus();
  }

  /// [opening]: pixels towards fully open.
  void _onDragDelta(AnimationController side, double width, double opening) {
    if (width <= 0) return;
    side.value = (side.value + opening / width).clamp(0.0, 1.0);
  }

  /// [velocity]: pixels a second towards fully open.
  void _onDragEnd(AnimationController side, double width, double velocity) {
    if (velocity.abs() >= kMinFlingVelocity && width > 0) {
      final target = velocity > 0 ? 1.0 : 0.0;
      if (AppMotion.reduced(context)) {
        side.value = target;
        return;
      }
      // Not `fling`, which refuses a spring with any bounce. The controller's
      // bounds clip it: the bounce shapes the arrival, nothing goes past the edge.
      final spring = AppMotion.settle(AppMotion.flingSpring, side.value, target, velocity / width, landing: false);
      if (velocity > 0) {
        side.animateWith(spring);
      } else {
        side.animateBackWith(spring);
      }
      return;
    }
    if (side.value >= 0.5) {
      _slideOpen(side);
    } else {
      _slideClosed(side);
    }
  }

  void _openDestination(DrawerDestination destination) {
    final page = switch (destination) {
      // The active host's Workspace Pilot Web, as every other 网页版 entry opens it.
      DrawerDestination.web => null,
      DrawerDestination.remote => const RemoteScreen(),
      DrawerDestination.plugins => const PluginsScreen(),
      DrawerDestination.engine => const EngineScreen(),
      DrawerDestination.settings => const SettingsScreen(),
      DrawerDestination.settingsSearch => const SettingsSearchPage(),
      DrawerDestination.features => const AllFeaturesPage(),
    };
    if (page == null) {
      openDshWeb(context, ref);
    } else {
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    }
    // Close once the new page covers us, so "back" lands on the chat.
    Future<void>.delayed(AppMotion.slow, () {
      if (!mounted) return;
      _drawer.value = 0;
      _quickPanel.value = 0;
    });
  }

  /// The drawer's swipe (right to open, left to push back).
  Map<Type, GestureRecognizerFactory> get _drawerGestures {
    final settings = MediaQuery.maybeGestureSettingsOf(context);
    return {
      DrawerDragRecognizer: GestureRecognizerFactoryWithHandlers<DrawerDragRecognizer>(
        () => DrawerDragRecognizer(
          isOpen: () => _drawer.value > 0,
          onStart: () => _onDragStart(_drawer),
          onDelta: (dx) => _onDragDelta(_drawer, _drawerWidth(context), dx),
          onEnd: (velocity) => _onDragEnd(_drawer, _drawerWidth(context), velocity),
          debugOwner: this,
        ),
        (recognizer) => recognizer.gestureSettings = settings,
      ),
    };
  }

  /// The quick panel's swipe (left to open, right to push back).
  Map<Type, GestureRecognizerFactory> get _quickPanelGestures {
    final settings = MediaQuery.maybeGestureSettingsOf(context);
    return {
      QuickPanelDragRecognizer: GestureRecognizerFactoryWithHandlers<QuickPanelDragRecognizer>(
        () => QuickPanelDragRecognizer(
          isOpen: () => _quickPanel.value > 0,
          onStart: () => _onDragStart(_quickPanel),
          onDelta: (dx) => _onDragDelta(_quickPanel, _quickPanelWidth(context), -dx),
          onEnd: (velocity) => _onDragEnd(_quickPanel, _quickPanelWidth(context), -velocity),
          debugOwner: this,
        ),
        (recognizer) => recognizer.gestureSettings = settings,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final width = _drawerWidth(context);
    final sessionId = ref.watch(currentSessionProvider);
    final activeTitle = sessionId == null
        ? null
        : ref.watch(
            sessionsProvider.select(
              (s) => s.value?.where((item) => item.sessionId == sessionId).firstOrNull?.title,
            ),
          );
    _syncHandoffSession(sessionId, activeTitle);
    final prefs = ref.watch(layoutPrefsProvider);
    final localOnly = ref.watch(localOnlyModeProvider);
    // Keep saved OpenAI Relay profile auto-synced whenever the local PRoot engine becomes ready.
    ref.watch(openAiRelaySetupProvider);
    // Multi-select in a list on screen (the open drawer, or the sidebar):
    // back ends it before anything else.
    final selecting = ref.watch(drawerSelectionProvider.select((s) => s != null));
    final showPanelSlot = sessionId != null || _workbenchPinnedWithoutSession;
    final layout = _layout = AdaptiveLayout.resolve(
      window: MediaQuery.sizeOf(context),
      padding: MediaQuery.paddingOf(context),
      hasSession: showPanelSlot,
      sidebarOpen: prefs.sidebarOpen,
      panelOpen: sessionId == null ? _workbenchPinnedWithoutSession : prefs.panelOpen,
      preferredPanelWidth: prefs.customPanelWidth,
    );
    // No quick panel beside a sidebar (the swipes are off there), or once
    // it's turned off: one left open goes, at once, as the window changes.
    final sidebar = layout.left == LeftPane.sidebar;
    // With a conversation open the panel has that to show, whatever shortcuts it lists.
    final quickPanelOn =
        !sidebar && ref.watch(quickPanelProvider.select((p) => p.available || (p.swipe && sessionId != null)));
    if (!quickPanelOn && _quickPanel.value > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _quickPanel.value = 0;
      });
    }
    final chat = widget.chatBuilder?.call(_onMenu) ?? ChatScreen(onOpenDrawer: _onMenu, backdrop: false);
    // The floating pet outside the app hears every pet state.
    ref.listen<void>(petOverlayBridgeProvider, (_, _) {});
    return TabletShortcutsHost(
      onCommandPalette: _openCommandPalette,
      onNewConversation: () => ref.read(currentSessionProvider.notifier).select(null),
      onToggleSidebar: _onMenu,
      onToggleWorkbench: _toggleWorkbench,
      onSwitchWorkbenchTab: _openWorkbenchTab,
      onOpenHostSwitcher: () =>
          showHostSheet(context, onManage: () => _openDestination(DrawerDestination.remote)),
      onOpenAnnotateCanvas: () => unawaited(_openAnnotateCanvas()),
      onCycleSession: _cycleSession,
      onShowCheatSheet: () => unawaited(showShortcutCheatSheet(context)),
      child: CrossWindowDragDropOverlay(
        onDrop: _handleCrossWindowDrop,
        child: SafeModeNoticeListener(
      child: PhoneStopWatcher(
        child: PopScope(
          canPop: !_open && !_quickPanelOpen && !(selecting && sidebar),
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            final selection = ref.read(drawerSelectionProvider.notifier);
            if (_quickPanelOpen) {
              _closeQuickPanel();
            } else if (selection.active) {
              selection.end();
            } else {
              _closeDrawer();
            }
          },
          child: AnnotatedRegion<SystemUiOverlayStyle>(
            value: workspacePilotSystemOverlay(Theme.of(context).brightness),
            // 首页 / 对话 and the drawer: the custom wallpaper when one is in use.
            child: WallpaperBackdrop(
              child: _DrawerNoticeTheme(
                drawer: _drawer,
                identityBar: _identityBar,
                width: width,
                child: Scaffold(
                  backgroundColor: Colors.transparent,
                  // The chat screen handles the keyboard itself.
                  resizeToAvoidBottomInset: false,
                  body: Stack(
                    fit: StackFit.expand,
                    children: [
                      // Notifications: routes taps, raises the in-app banner (draws nothing here).
                      ChatAlertHost(onReveal: _revealChat),
                      // Background running cut off by the phone, or on HarmonyOS suspended with the app:
                      // one line under the header (draws nothing here).
                      if (ref.watch(androidSystemFeaturesProvider))
                        const BackgroundNetHost()
                      else ...[
                        const BackgroundPauseHost(),
                        if (ref.watch(operatingSystemProvider) == 'ohos') ...[
                          // 系统操作: its session and a handoff's prompt (draws nothing here).
                          const SystemActionsHost(),
                          // How a reset asked for before the app reopened came out (draws nothing).
                          const ResetReceiptHost(),
                        ],
                      ],
                      // Daily update check + install resume (suppressed in Pure Local Mode).
                      if (!localOnly) const UpdateLaunchCheck(),
                      // The voice model chosen during setup: download, resume, ready / failed notices (draws nothing).
                      const VoiceModelHost(),
                      // Star prompt (suppressed in Pure Local Mode).
                      if (!localOnly) StarPromptHost(drawer: _drawer, quickPanel: _quickPanel),
                      // App links / shared files: routes them to their feature (draws nothing).
                      const LinkHost(),
                      // Share codes (suppressed cloud sharing in Pure Local Mode).
                      if (!localOnly) const ShareCodeHost(),
                      // Character cards opened with the app: into 酒馆.
                      const TavernIntakeHost(),
                      // Share sheet, launcher shortcuts, the tile: into the chat (draws nothing).
                      SystemEntryHost(onReveal: _revealChat),
                      // Forum links (suppressed in Pure Local Mode).
                      if (!localOnly) const ForumLinkHost(),
                      // DS Bot: keeps its feed and notifications alive with the shell.
                      const BotAlertsHost(),
                      ExcludeSemantics(
                        excluding: _open || _quickPanelOpen,
                        child: _SideParallax(
                          drawer: _drawer,
                          drawerWidth: width,
                          quickPanel: _quickPanel,
                          quickPanelWidth: _quickPanelWidth(context),
                          child: _PauseBackdropBlur(
                            paused: !sidebar && (_open || _quickPanelOpen),
                            child: RepaintBoundary(
                              child: AdaptiveScaffold(
                            layout: layout,
                            // Stored choices arriving at launch snap into place.
                            animate: prefs.loaded,
                            onPanelResize: (w) => ref.read(layoutPrefsProvider.notifier).previewPanelWidth(w),
                            onPanelResizeEnd: (w) => unawaited(ref.read(layoutPrefsProvider.notifier).setPanelWidth(w)),
                            onPanelResizeReset: () =>
                                unawaited(ref.read(layoutPrefsProvider.notifier).setPanelWidth(null)),
                            body: RawGestureDetector(
                              // translucent: join the hit chain without swallowing taps
                              // meant for the chat; wraps the whole chat column so empty
                              // areas still drag. Not 对话详情 beside it: its tabs swipe.
                              // No drawer to pull while the sidebar shows.
                              behavior: HitTestBehavior.translucent,
                              gestures: {if (!sidebar) ..._drawerGestures, if (quickPanelOn) ..._quickPanelGestures},
                              child: chat,
                            ),
                            sidebar: SessionsDrawer(
                              key: const ValueKey('persistent-sidebar'),
                              // It stays: picking a conversation just shows it.
                              onClose: () {},
                              onOpen: _openDestination,
                              onCommandPalette: _openCommandPalette,
                              onToggleWorkbench: _toggleWorkbench,
                              workbenchOpen: layout.panelShown,
                            ),
                            rail: AdaptiveRail(
                              onMenu: _onMenu,
                              menuTooltip: AdaptiveChrome.menuTooltipFor(layout),
                              onSearch: _search,
                              onHost: () =>
                                  showHostSheet(context, onManage: () => _openDestination(DrawerDestination.remote)),
                              onWeb: () => _openDestination(DrawerDestination.web),
                              onSettings: () => _openDestination(DrawerDestination.settings),
                              onWorkbench: _toggleWorkbench,
                              onCommandPalette: _openCommandPalette,
                            ),
                            panel: layout.panelAvailable
                                ? WorkbenchDock(
                                    key: ValueKey('workbench-${sessionId ?? 'new-chat'}'),
                                    sessionId: sessionId,
                                    opsBuilder: (_) => const OpsCockpitView(),
                                    onSendPromptToChat: _sendPromptToActiveSession,
                                    onCollapse: _collapseWorkbench,
                                  )
                                : null,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (!sidebar) ...[
                        Positioned.fill(
                          // The open drawer and its scrim take the swipe that pushes it
                          // back; closed, nothing here is hit.
                          child: RawGestureDetector(
                            behavior: HitTestBehavior.deferToChild,
                            gestures: _drawerGestures,
                            child: _DrawerOverlay(
                              animation: _drawer,
                              width: width,
                              drawer: SessionsDrawer(
                                onClose: _closeDrawer,
                                onOpen: _openDestination,
                                identityBarHeight: _identityBar,
                                drawerMotion: _drawer,
                                onCommandPalette: () {
                                  _closeDrawer();
                                  _openCommandPalette();
                                },
                                onToggleWorkbench: () {
                                  _closeDrawer();
                                  _toggleWorkbench();
                                },
                                workbenchOpen: layout.panelShown,
                              ),
                              onClose: _closeDrawer,
                            ),
                          ),
                        ),
                        Positioned.fill(
                          child: RawGestureDetector(
                            behavior: HitTestBehavior.deferToChild,
                            gestures: quickPanelOn ? _quickPanelGestures : const {},
                            child: _DrawerOverlay(
                              animation: _quickPanel,
                              width: _quickPanelWidth(context),
                              fromRight: true,
                              drawer: QuickPanel(
                                motion: _quickPanel,
                                onOpen: _openDestination,
                                onClose: _closeQuickPanel,
                                sessionId: _quickPanelOpen ? sessionId : null,
                              ),
                              onClose: _closeQuickPanel,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
        ),
      ),
    );
  }
}

/// While the drawer is pulled over, notices (floating SnackBars without a
/// margin of their own) stand inside it: [SessionsDrawer.contentEdge] in from
/// either side of its content and [composerToastGap] above its identity bar,
/// clear of every key. Closed, the theme's placement is untouched; in
/// between they follow the drawer. Only SnackBars depend on this, so the
/// chat underneath still never rebuilds while the drawer moves.
class _DrawerNoticeTheme extends StatefulWidget {
  const _DrawerNoticeTheme({required this.drawer, required this.identityBar, required this.width, required this.child});

  final Animation<double> drawer;
  final ValueListenable<double> identityBar;

  /// The drawer's width, its content starting after the left inset.
  final double width;
  final Widget child;

  @override
  State<_DrawerNoticeTheme> createState() => _DrawerNoticeThemeState();
}

class _DrawerNoticeThemeState extends State<_DrawerNoticeTheme> {
  bool _drawerOpen = false;

  @override
  void initState() {
    super.initState();
    _drawerOpen = widget.drawer.status != AnimationStatus.dismissed;
    widget.drawer.addStatusListener(_onDrawerStatus);
    widget.identityBar.addListener(_onIdentityBar);
  }

  @override
  void didUpdateWidget(_DrawerNoticeTheme old) {
    super.didUpdateWidget(old);
    if (old.drawer != widget.drawer) {
      old.drawer.removeStatusListener(_onDrawerStatus);
      widget.drawer.addStatusListener(_onDrawerStatus);
      _drawerOpen = widget.drawer.status != AnimationStatus.dismissed;
    }
    if (old.identityBar != widget.identityBar) {
      old.identityBar.removeListener(_onIdentityBar);
      widget.identityBar.addListener(_onIdentityBar);
    }
  }

  @override
  void dispose() {
    widget.drawer.removeStatusListener(_onDrawerStatus);
    widget.identityBar.removeListener(_onIdentityBar);
    super.dispose();
  }

  void _onDrawerStatus(AnimationStatus status) {
    final open = status != AnimationStatus.dismissed;
    if (open != _drawerOpen) {
      setState(() => _drawerOpen = open);
    }
  }

  void _onIdentityBar() {
    if (_drawerOpen && mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final base = SnackBarTheme.of(context);
    final closed = base.insetPadding;
    var data = base;
    if (closed != null && _drawerOpen && widget.identityBar.value > 0) {
      final screen = MediaQuery.sizeOf(context).width;
      final padding = MediaQuery.paddingOf(context);
      final open = EdgeInsets.fromLTRB(
        SessionsDrawer.contentEdge,
        closed.top,
        math.max(0.0, screen - padding.right - widget.width + SessionsDrawer.contentEdge),
        widget.identityBar.value + composerToastGap,
      );
      data = base.copyWith(insetPadding: open);
    }
    return SnackBarTheme(data: data, child: widget.child);
  }
}

/// Scrim + drawer panel; the only part that rebuilds while the drawer moves. The
/// panel keeps its state when closed, while Visibility suppresses painting,
/// semantics and tickers until the first drag frame reveals it. [QuickPanel]
/// comes the same way, [fromRight].
/// The fluid tier: as a side panel slides over, the page below drifts a little the
/// same way. Only a translation: scaling would make its glass re-sample at a new size.
class _SideParallax extends StatelessWidget {
  const _SideParallax({
    required this.drawer,
    required this.drawerWidth,
    required this.quickPanel,
    required this.quickPanelWidth,
    required this.child,
  });

  final Animation<double> drawer;
  final double drawerWidth;
  final Animation<double> quickPanel;
  final double quickPanelWidth;
  final Widget child;

  static const _share = 0.14;

  @override
  Widget build(BuildContext context) {
    // Android Impeller has no RasterCache; translating the whole chat underneath forces
    // full-screen offscreen re-rasterization of every visible widget on each drag frame.
    final active = AppMotion.fluid(context) && defaultTargetPlatform != TargetPlatform.android;
    if (!active) return child;
    return AnimatedBuilder(
      animation: Listenable.merge([drawer, quickPanel]),
      child: child,
      builder: (context, child) => Transform.translate(
        offset: Offset(_share * (drawer.value * drawerWidth - quickPanel.value * quickPanelWidth), 0),
        child: child,
      ),
    );
  }
}

/// Keeps a constant [Theme] widget depth above [AdaptiveScaffold] while pausing
/// [WorkspacePilotSurfaces.blurEnabled] underneath open/sliding mobile overlay drawers.
class _PauseBackdropBlur extends StatelessWidget {
  const _PauseBackdropBlur({required this.paused, required this.child});

  final bool paused;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final surfaces = theme.extension<WorkspacePilotSurfaces>();
    if (defaultTargetPlatform == TargetPlatform.android && (surfaces == null || !surfaces.blurExplicit)) {
      return child;
    }
    final data = paused && surfaces != null && surfaces.blurEnabled
        ? theme.copyWith(
            extensions: [
              for (final e in theme.extensions.values)
                if (e is! WorkspacePilotSurfaces) e,
              surfaces.copyWith(blurEnabled: false),
            ],
          )
        : theme;
    return Theme(data: data, child: child);
  }
}

class _DrawerOverlay extends StatelessWidget {
  const _DrawerOverlay({
    required this.animation,
    required this.width,
    required this.drawer,
    required this.onClose,
    this.fromRight = false,
  });

  final Animation<double> animation;
  final double width;
  final Widget drawer;
  final VoidCallback onClose;
  final bool fromRight;

  @override
  Widget build(BuildContext context) {
    final scrim = WorkspacePilotSurfaces.of(context).scrim;
    return AnimatedBuilder(
      animation: animation,
      child: RepaintBoundary(child: drawer),
      builder: (context, drawer) {
        final progress = animation.value;
        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: IgnorePointer(
                ignoring: progress == 0,
                child: GestureDetector(
                  onTap: onClose,
                  child: ColoredBox(color: scrim.withValues(alpha: scrim.a * progress)),
                ),
              ),
            ),
            // 面板位置用 Transform 走(paint-only):每帧改 Positioned.left 会让
            // Stack 和整块抽屉重新布局,拖动时白白多一层成本。
            Positioned(
              left: fromRight ? null : 0,
              right: fromRight ? 0 : null,
              top: 0,
              bottom: 0,
              width: width,
              child: Visibility(
                visible: progress > 0,
                maintainState: true,
                child: Transform.translate(
                  offset: Offset((progress - 1) * (width + 24) * (fromRight ? -1 : 1), 0),
                  child: drawer!,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
