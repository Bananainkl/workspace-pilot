import 'package:workspace_pilot/knowledge/kb_models.dart';
import 'package:workspace_pilot/ui/chat/chat_screen.dart';
import 'package:workspace_pilot/ui/chat/widgets/user_bubble.dart';
import 'package:workspace_pilot/ui/theme/theme.dart';
import 'package:flutter/material.dart';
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

  void expectReadablePill(WidgetTester tester, Finder textFinder, {required Brightness brightness}) {
    expect(textFinder, findsOneWidget);
    final text = tester.widget<Text>(textFinder);
    final fg = text.style!.color!;
    final materialFinder = find.ancestor(of: textFinder, matching: find.byType(Material));
    final material = tester.widget<Material>(materialFinder.first);
    final bg = material.color!;
    expect(bg.a, 1.0, reason: 'KB pill background must be opaque so text never washes out');
    if (brightness == Brightness.dark) {
      expect(bg.computeLuminance(), lessThan(0.15), reason: 'Dark mode KB pill bg must stay dark slate, got $bg');
    }
    expect(contrastRatio(fg, bg), greaterThanOrEqualTo(7.0), reason: 'KB pill contrast fg=$fg on bg=$bg');
  }

  for (final brightness in Brightness.values) {
    for (final highContrast in const [false, true]) {
      testWidgets(
        'main screen project knowledge badge is legible in ${brightness.name} (highContrast=$highContrast)',
        (tester) async {
          useWindow(tester, const Size(420, 880));
          mockClipboard(tester);
          tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(
            highContrast: highContrast,
          );
          addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

          await tester.pumpWidget(homeApp(brightness: brightness));
          await pumpFrames(tester, 6);

          expect(find.byType(ChatScreen), findsOneWidget);
          expectReadablePill(tester, find.text('项目知识库'), brightness: brightness);
        },
      );

      testWidgets(
        'user bubble project citation chip is legible in ${brightness.name} (highContrast=$highContrast)',
        (tester) async {
          useWindow(tester, const Size(420, 880));
          mockClipboard(tester);
          tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(
            highContrast: highContrast,
          );
          addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

          await tester.pumpWidget(
            testApp(
              Scaffold(
                body: Center(
                  child: UserBubble(
                    text: '项目文档详情',
                    kbCitations: const [
                      KbCitation(index: 1, title: '示例项目资料', locator: 'p.1'),
                    ],
                  ),
                ),
              ),
              brightness: brightness,
            ),
          );
          await tester.pump();
          expectReadablePill(tester, find.text('已引用项目知识库 · 1 段'), brightness: brightness);
        },
      );
    }
  }
}
