import 'package:workspace_pilot/ui/shell/adaptive/adaptive_layout.dart';
import 'package:workspace_pilot/ui/shell/shortcuts/tablet_shortcuts.dart';
import 'package:workspace_pilot/ui/theme/workbench_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Xiaomi Pad 8 Pro (3:2 3200x2136) & HyperOS 3 adaptive breakpoints', () {
    test('classifies HyperOS 1:9 sliver, phone, medium, expanded, and workstation', () {
      expect(WorkbenchTier.of(320, 950), WorkbenchTier.sliver);
      expect(WorkbenchTier.of(390, 844), WorkbenchTier.phone);
      expect(WorkbenchTier.of(700, 950), WorkbenchTier.medium);
      expect(WorkbenchTier.of(950, 1422), WorkbenchTier.expanded);
      expect(WorkbenchTier.of(1422, 950), WorkbenchTier.workstation);
      // Short landscape phone remains phone tier regardless of width.
      expect(WorkbenchTier.of(1280, 420), WorkbenchTier.phone);
    });

    test('Pad 8 Pro landscape allows resizable workbench up to 55% while preserving chatMin', () {
      final layout = AdaptiveLayout.resolve(
        window: const Size(1422, 950),
        hasSession: true,
        preferredPanelWidth: 720,
      );
      expect(layout.windowClass, WindowClass.expanded);
      expect(layout.tier, WorkbenchTier.workstation);
      expect(layout.isWorkstation, isTrue);
      expect(layout.panelShown, isTrue);
      expect(layout.panelWidth, 720);
      expect(layout.chatRect.width, greaterThanOrEqualTo(AdaptiveMetrics.chatMin));
    });

    test('excessive drag request clamps safely below resizable ceiling and chatMin', () {
      final layout = AdaptiveLayout.resolve(
        window: const Size(1422, 950),
        hasSession: true,
        preferredPanelWidth: 1200,
      );
      expect(layout.panelWidth, lessThanOrEqualTo(AdaptiveMetrics.panelResizableMax(1422)));
      expect(layout.chatRect.width, greaterThanOrEqualTo(AdaptiveMetrics.chatMin));
    });

    test('HyperOS 1:9 sliver split hides persistent columns cleanly', () {
      final sliver = AdaptiveLayout.resolve(
        window: const Size(320, 950),
        hasSession: true,
      );
      expect(sliver.isSliver, isTrue);
      expect(sliver.left, LeftPane.none);
      expect(sliver.panelShown, isFalse);
      expect(sliver.chatRect.width, 320);
    });

    test('WorkbenchTokens exposes distinct light, dark, and high-contrast states', () {
      final light = WorkbenchTokens.light();
      final dark = WorkbenchTokens.dark();
      final hcLight = WorkbenchTokens.highContrastLight();
      final hcDark = WorkbenchTokens.highContrastDark();
      expect(light.highContrast, isFalse);
      expect(dark.highContrast, isFalse);
      expect(hcLight.highContrast, isTrue);
      expect(hcDark.highContrast, isTrue);
      expect(hcLight.focusRingWidth, greaterThan(light.focusRingWidth));
      expect(hcDark.focusRingWidth, greaterThan(dark.focusRingWidth));
    });

    testWidgets(
      'TabletShortcutsHost dispatches Ctrl+K, Ctrl+J, Ctrl+B on Android without TextField focus',
      (tester) async {
        var paletteCount = 0;
        var workbenchCount = 0;
        var sidebarCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: TabletShortcutsHost(
              onCommandPalette: () => paletteCount++,
              onNewConversation: () {},
              onToggleSidebar: () => sidebarCount++,
              onToggleWorkbench: () => workbenchCount++,
              onSwitchWorkbenchTab: (_) {},
              onOpenHostSwitcher: () {},
              onOpenAnnotateCanvas: () {},
              onCycleSession: (_) {},
              onShowCheatSheet: () {},
              child: const Scaffold(body: Center(child: Text('No TextField Focused'))),
            ),
          ),
        );

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyJ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyJ);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyB);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyB);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();

        expect(paletteCount, 1);
        expect(workbenchCount, 1);
        expect(sidebarCount, 1);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  });
}
