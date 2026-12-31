import 'package:workspace_pilot/state/chat_state.dart';
import 'package:workspace_pilot/state/session_modes.dart';
import 'package:workspace_pilot/ui/chat/chat_header.dart';
import 'package:workspace_pilot/ui/chat/chat_screen.dart';
import 'package:workspace_pilot/ui/chat/composer.dart';
import 'package:workspace_pilot/ui/chat/widgets/activity_strip.dart';
import 'package:workspace_pilot/ui/chat/widgets/permission_pill.dart';
import 'package:workspace_pilot/ui/chat/widgets/reply_status_footer.dart';
import 'package:workspace_pilot/ui/common/m3e_components.dart';
import 'package:workspace_pilot/ui/common/status_dot.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';
import 'support/run_info_fixture.dart';

void main() {
  setUpAll(loadTestFonts);

  testWidgets('ChatHeader renders short wavy progress when busy and dot when idle', (tester) async {
    Widget wrap(HeaderStatus status) => testApp(
      Scaffold(
        body: ChatHeader(
          title: 'Test',
          status: status,
          onOpenDrawer: () {},
          onNewChat: () {},
        ),
      ),
      overrides: ChatHarness().overrides,
    );

    await tester.pumpWidget(wrap(const HeaderStatus(StatusTone.ok, '本机')));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('header-idle-dot')), findsOneWidget);
    expect(find.byKey(const ValueKey('header-busy-wave')), findsNothing);

    await tester.pumpWidget(wrap(const HeaderStatus(StatusTone.busy, '生成中')));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('header-busy-wave')), findsOneWidget);
    final wave = tester.widget<M3ExpressiveWavyProgress>(find.byKey(const ValueKey('header-busy-wave')));
    expect(wave.width, isNotNull);
    expect(wave.width!, lessThanOrEqualTo(48));
    expect(tester.takeException(), isNull);
  });

  testWidgets('ReplyStatusFooter stays below reply with timer + quiet permission chip and no composer bar', (
    tester,
  ) async {
    usePhoneView(tester);
    final running = runInfoState();
    final harness = ChatHarness(
      session: 's1',
      states: {
        's1': ChatState(
          items: running.items,
          running: true,
          loading: false,
          turns: running.turns,
        ),
      },
    );
    await tester.pumpWidget(
      testApp(
        const ChatScreen(),
        overrides: [
          ...harness.overrides,
          sessionModesProvider('s1').overrideWithValue(
            const SessionModes(preset: 'danger-full-access'),
          ),
        ],
      ),
    );
    await pumpFrames(tester, 6);

    expect(find.byType(ActivityStrip), findsNothing);
    expect(find.byType(StripRiskChip), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byType(ReplyStatusFooter), findsOneWidget);
    expect(find.byKey(const ValueKey('reply-footer-timer')), findsOneWidget);
    expect(find.byKey(const ValueKey('reply-footer-permission')), findsOneWidget);

    final footerRect = tester.getRect(find.byType(ReplyStatusFooter));
    final composerRect = tester.getRect(find.byType(Composer));
    expect(footerRect.bottom, lessThanOrEqualTo(composerRect.top + 1));

    await tester.tap(find.byKey(const ValueKey('reply-footer-permission')));
    await pumpFrames(tester, 6);
    expect(find.text('本对话的权限'), findsOneWidget);
  });
}
