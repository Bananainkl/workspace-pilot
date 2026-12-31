import 'package:workspace_pilot/state/adaptive_layout_state.dart';
import 'package:workspace_pilot/ui/chat/chat_header.dart';
import 'package:workspace_pilot/ui/chat/chat_screen.dart';
import 'package:workspace_pilot/ui/chat/composer.dart';
import 'package:workspace_pilot/ui/chat/empty_state.dart';
import 'package:workspace_pilot/ui/shell/sessions_drawer.dart';
import 'package:workspace_pilot/ui/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart';
import '../shell/adaptive/support.dart';

void main() {
  setUpAll(loadTestFonts);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    freezeClocks();
  });

  tearDown(thawClocks);

  testWidgets('high-pixel tablet bypasses BackdropFilter unless blurExplicit is true', (tester) async {
    tester.view.devicePixelRatio = 2.0;
    tester.view.physicalSize = const Size(3200, 2136);
    addTearDown(tester.view.reset);

    Widget buildWith({required bool blurExplicit}) => MaterialApp(
      themeAnimationStyle: AnimationStyle.noAnimation,
      theme: buildLightTheme(glassBlurExplicit: blurExplicit),
      home: const Scaffold(
        body: GlassSurface(tier: GlassTier.chrome, child: SizedBox(width: 200, height: 48)),
      ),
    );

    await tester.pumpWidget(buildWith(blurExplicit: false));
    expect(find.byType(BackdropFilter), findsNothing);

    await tester.pumpWidget(buildWith(blurExplicit: true));
    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets('wide tablet HomeShell mounts only one SessionsDrawer', (tester) async {
    useWindow(tester, const Size(1280, 800));
    mockClipboard(tester);
    await tester.pumpWidget(homeApp(prefs: const LayoutPrefs(loaded: true, panelOpen: false)));
    await pumpFrames(tester, 6);
    expect(find.byType(SessionsDrawer, skipOffstage: false), findsOneWidget);
  });

  testWidgets('mobile drawer opening pauses underlying ChatScreen blur and shares one BackdropKey', (tester) async {
    useWindow(tester, const Size(390, 844));
    mockClipboard(tester);
    await tester.pumpWidget(homeApp());
    await pumpFrames(tester, 6);

    final chatElement = tester.element(find.byType(ChatScreen));
    final headerFilter = tester.renderObject<RenderBackdropFilter>(
      find.descendant(of: find.byType(ChatHeader), matching: find.byType(BackdropFilter)).first,
    );
    final composerFilter = tester.renderObject<RenderBackdropFilter>(
      find.descendant(of: find.byType(Composer), matching: find.byType(BackdropFilter)).first,
    );
    expect(headerFilter.backdropKey, isNotNull);
    expect(composerFilter.backdropKey, same(headerFilter.backdropKey));
    expect(find.descendant(of: find.byType(ChatScreen), matching: find.byType(BackdropFilter)), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('chat-menu')));
    await pumpFrames(tester, 6);

    expect(tester.element(find.byType(ChatScreen)), same(chatElement));
    expect(find.descendant(of: find.byType(ChatScreen), matching: find.byType(BackdropFilter)), findsNothing);
    expect(find.descendant(of: find.byType(SessionsDrawer), matching: find.byType(BackdropFilter)), findsNothing);
  });

  testWidgets('empty state BrandMark stops scheduling idle frames', (tester) async {
    useWindow(tester, const Size(390, 844));
    mockClipboard(tester);
    await tester.pumpWidget(homeApp(session: null));
    await pumpFrames(tester, 10);
    expect(find.byType(ChatEmptyState), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
