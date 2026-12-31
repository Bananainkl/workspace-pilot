import 'package:workspace_pilot/ui/common/capsule_chip.dart';
import 'package:workspace_pilot/ui/common/status_chip.dart';
import 'package:workspace_pilot/ui/common/streaming_cursor.dart';
import 'package:workspace_pilot/ui/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final theme in [buildLightTheme(), buildDarkTheme()]) {
    final scheme = theme.colorScheme;
    final surfaces = theme.extension<WorkspacePilotSurfaces>()!;
    // An opaque card as it sits on the page, and the opaque sheet.
    final card = Color.alphaBlend(surfaces.card.fill, surfaces.backdropTop);
    final sheet = surfaces.sheet.fallbackFill;

    test('switch: M3E outline off, elastic check knob on, visible track off, faded when disabled: '
        '${theme.brightness}', () {
      final sw = theme.switchTheme;
      const on = {WidgetState.selected};
      const off = <WidgetState>{};
      const offDisabled = {WidgetState.disabled};
      const onDisabled = {WidgetState.selected, WidgetState.disabled};
      // M3E switch: check icon only when selected so the off knob shrinks natively and grows on toggle.
      expect(sw.thumbIcon!.resolve(off), isNull);
      expect(sw.thumbIcon!.resolve(on), isNotNull);
      expect(sw.trackOutlineColor!.resolve(on), Colors.transparent);
      expect(sw.trackOutlineColor!.resolve(off)!.a, greaterThan(0.5));
      expect(sw.trackOutlineWidth!.resolve(off), greaterThan(1.0));
      expect(sw.trackOutlineWidth!.resolve(on), 0.0);
      final onKnob = sw.thumbColor!.resolve(on)!;
      expect(contrastRatio(sw.thumbIcon!.resolve(on)!.color!, onKnob), greaterThan(3));
      // On: the accent; off: surfaceContainerHighest track + outline knob.
      expect(sw.trackColor!.resolve(on), scheme.primary);
      final offKnob = sw.thumbColor!.resolve(off)!;
      expect(sw.trackColor!.resolve(offDisabled)!.a, lessThan(sw.trackColor!.resolve(off)!.a / 2));
      expect(sw.trackColor!.resolve(onDisabled)!.a, lessThan(0.5));
      expect(sw.thumbColor!.resolve(offDisabled)!.a, lessThan(offKnob.a));
    });

    test('outlined button: border visible on cards and sheets, halved when disabled: '
        '${theme.brightness}', () {
      final side = theme.outlinedButtonTheme.style!.side!;
      final border = side.resolve({})!.color;
      for (final ground in [card, sheet]) {
        final ratio = contrastRatio(Color.alphaBlend(border, ground), ground);
        expect(ratio, greaterThan(1.35), reason: 'visible on $ground');
        expect(ratio, lessThan(2.2), reason: 'still quieter than a field outline');
      }
      expect(side.resolve({WidgetState.disabled})!.color.a, closeTo(border.a / 2, 0.01));
    });
  }

  testWidgets('dark capsule uses a transparent canvas inside its card', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildDarkTheme(),
        home: Scaffold(
          body: GlassSurface(
            tier: GlassTier.card,
            child: CapsuleChoiceChip(label: '选项', selected: false, onSelected: () {}),
          ),
        ),
      ),
    );
    final chip = tester.element(find.byType(ChoiceChip));
    expect(Theme.of(chip).canvasColor, Colors.transparent);
    final materials = find.descendant(of: find.byType(ChoiceChip), matching: find.byType(Material));
    expect(materials, findsWidgets);
    for (final element in materials.evaluate()) {
      expect(Theme.of(element).canvasColor, Colors.transparent);
    }
  });

  testWidgets('rebuilds reuse all three opacity animations', (tester) async {
    var rebuilds = 0;
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return Column(
                children: [
                  StreamingCursor(color: rebuilds.isEven ? Colors.blue : Colors.red),
                  StatusDot(tone: StatusTone.busy, size: rebuilds.isEven ? 8 : 9),
                  AnimatedStatusDot(tone: rebuilds.isEven ? StatusTone.busy : StatusTone.ok),
                ],
              );
            },
          ),
        ),
      ),
    );
    List<Animation<double>> animations() => [
      for (final type in [StreamingCursor, AnimatedStatusDot])
        tester
            .widget<FadeTransition>(find.descendant(of: find.byType(type), matching: find.byType(FadeTransition)).first)
            .opacity,
    ];
    final before = animations();
    final dotState = tester.state(find.byType(StatusDot));
    for (var i = 0; i < 3; i++) {
      rebuild(() => rebuilds++);
      await tester.pump(const Duration(milliseconds: 1));
      expect(animations(), pairwiseCompare(before, identical, 'same animation'));
      expect(tester.state(find.byType(StatusDot)), same(dotState));
    }
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
    expect(tester.binding.transientCallbackCount, 0);
  });
}
