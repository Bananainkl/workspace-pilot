import 'dart:math' as math;

import 'package:workspace_pilot/ui/common/m3e_components.dart';
import 'package:workspace_pilot/ui/common/typing_indicator.dart';
import 'package:workspace_pilot/ui/shell/brand_mark.dart';
import 'package:workspace_pilot/ui/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

double _dampingRatio(SpringDescription s) => s.damping / (2 * math.sqrt(s.stiffness * s.mass));

void main() {
  group('Official Material 3 Expressive 6-token motion scheme', () {
    test('expressive spatial & effects springs match exact official Google M3E values', () {
      expect(AppMotion.expressiveFastSpatial.stiffness, 800.0);
      expect(_dampingRatio(AppMotion.expressiveFastSpatial), closeTo(0.6, 1e-6));

      expect(AppMotion.expressiveDefaultSpatial.stiffness, 380.0);
      expect(_dampingRatio(AppMotion.expressiveDefaultSpatial), closeTo(0.8, 1e-6));

      expect(AppMotion.expressiveSlowSpatial.stiffness, 200.0);
      expect(_dampingRatio(AppMotion.expressiveSlowSpatial), closeTo(0.8, 1e-6));

      expect(AppMotion.expressiveFastEffects.stiffness, 3800.0);
      expect(_dampingRatio(AppMotion.expressiveFastEffects), closeTo(1.0, 1e-6));

      expect(AppMotion.expressiveDefaultEffects.stiffness, 1600.0);
      expect(_dampingRatio(AppMotion.expressiveDefaultEffects), closeTo(1.0, 1e-6));

      expect(AppMotion.expressiveSlowEffects.stiffness, 800.0);
      expect(_dampingRatio(AppMotion.expressiveSlowEffects), closeTo(1.0, 1e-6));
    });

    test('standard motion scheme matches exact official M3 Standard spring tokens', () {
      expect(AppMotion.standardFastSpatial.stiffness, 1400.0);
      expect(_dampingRatio(AppMotion.standardFastSpatial), closeTo(0.9, 1e-6));

      expect(AppMotion.standardDefaultSpatial.stiffness, 700.0);
      expect(_dampingRatio(AppMotion.standardDefaultSpatial), closeTo(0.9, 1e-6));

      expect(AppMotion.standardSlowSpatial.stiffness, 300.0);
      expect(_dampingRatio(AppMotion.standardSlowSpatial), closeTo(0.9, 1e-6));
    });

    test('spatial curves overshoot organically while effects curves never exceed [0, 1]', () {
      for (final spatial in [
        AppMotion.expressiveFastSpatialCurve,
        AppMotion.expressiveSpatialCurve,
        AppMotion.expressiveSlowSpatialCurve,
      ]) {
        final samples = [for (var i = 1; i < 100; i++) spatial.transform(i / 100)];
        expect(samples.reduce(math.max), greaterThan(1.01));
        expect(spatial.transform(1.0), 1.0);
      }

      for (final effects in [
        AppMotion.expressiveFastEffectsCurve,
        AppMotion.expressiveDefaultEffectsCurve,
        AppMotion.expressiveSlowEffectsCurve,
      ]) {
        for (var i = 0; i <= 100; i++) {
          final v = effects.transform(i / 100);
          expect(v, inInclusiveRange(0.0, 1.0));
        }
      }
    });

    test('ThemeData exposes M3ExpressiveMotionScheme and M3ExpressiveTypography extensions', () {
      final lightFluid = buildLightTheme(accent: AppAccent.expressive, fluid: true);
      final darkStandard = buildDarkTheme(accent: AppAccent.expressive, fluid: false);

      expect(lightFluid.extension<M3ExpressiveMotionScheme>()?.isExpressive, isTrue);
      expect(darkStandard.extension<M3ExpressiveMotionScheme>()?.isExpressive, isFalse);

      final typo = lightFluid.extension<M3ExpressiveTypography>();
      expect(typo, isNotNull);
      expect(typo!.displaySmallEmphasized.fontWeight, FontWeight.w800);
      expect(typo.labelLargeEmphasized.fontWeight, FontWeight.w700);
    });
  });

  group('Material 3 Expressive 12-shape organic geometry & morphing', () {
    test('all 12 M3ShapeKind values produce valid 72-point contours and closed paths', () {
      const rect = Rect.fromLTWH(0, 0, 64, 64);
      for (final kind in M3ShapeKind.values) {
        final pts = M3ExpressiveGeometry.sampleUnit(kind);
        expect(pts.length, M3ExpressiveGeometry.sampleCount);
        for (final p in pts) {
          expect(p.dx.isFinite && p.dy.isFinite, isTrue);
          expect(p.dx.abs(), lessThanOrEqualTo(1.05));
          expect(p.dy.abs(), lessThanOrEqualTo(1.05));
        }
        final path = M3ExpressiveGeometry.buildPath(kind, rect);
        final bounds = path.getBounds();
        expect(bounds.width, greaterThan(30));
        expect(bounds.height, greaterThan(30));
      }
    });

    test('loadingMorphSequence follows the official 7-shape M3E order', () {
      expect(M3ExpressiveGeometry.loadingMorphSequence, const [
        M3ShapeKind.softBurst,
        M3ShapeKind.cookie9Sided,
        M3ShapeKind.pentagon,
        M3ShapeKind.pill,
        M3ShapeKind.cookie7Sided,
        M3ShapeKind.cookie4Sided,
        M3ShapeKind.oval,
      ]);
    });

    test('M3ExpressiveShapeBorder smoothly lerps between organic shapes and StadiumBorder', () {
      const a = M3ExpressiveShapeBorder(kind: M3ShapeKind.softBurst);
      const b = M3ExpressiveShapeBorder(kind: M3ShapeKind.clover4Leaf, rotationRadians: 0.5);
      final mid = ShapeBorder.lerp(a, b, 0.5) as M3ExpressiveShapeBorder?;
      expect(mid, isNotNull);
      expect(mid!.kind, M3ShapeKind.softBurst);
      expect(mid.morphTo, M3ShapeKind.clover4Leaf);
      expect(mid.morphProgress, closeTo(0.5, 1e-6));
      expect(mid.rotationRadians, closeTo(0.25, 1e-6));

      final fromPill = ShapeBorder.lerp(const StadiumBorder(), a, 0.4) as M3ExpressiveShapeBorder?;
      expect(fromPill, isNotNull);
      expect(fromPill!.kind, M3ShapeKind.pill);
      expect(fromPill.morphTo, M3ShapeKind.softBurst);
    });
  });

  group('Flagship Material 3 Expressive components', () {
    Widget wrap(Widget child, {Brightness brightness = Brightness.light, bool disableAnimations = false}) => MaterialApp(
      theme: buildLightTheme(accent: AppAccent.expressive, fluid: true),
      darkTheme: buildDarkTheme(accent: AppAccent.expressive, fluid: true),
      themeMode: brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
      themeAnimationStyle: AnimationStyle.noAnimation,
      builder: (context, inner) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: disableAnimations),
        child: AppMotionScope(fluid: !disableAnimations, child: inner!),
      ),
      home: Scaffold(body: Center(child: child)),
    );

    testWidgets('M3ExpressiveLoadingIndicator morphs continuously and halts under reduced motion', (tester) async {
      await tester.pumpWidget(wrap(const M3ExpressiveLoadingIndicator(size: 40, contained: true)));
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pump(const Duration(milliseconds: 700));
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        wrap(const M3ExpressiveLoadingIndicator(size: 40, contained: true), disableAnimations: true),
      );
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);

      // TypingIndicator delegates directly to M3ExpressiveLoadingIndicator.
      await tester.pumpWidget(wrap(const TypingIndicator(), disableAnimations: true));
      expect(find.byType(M3ExpressiveLoadingIndicator), findsOneWidget);
    });

    testWidgets('M3ExpressiveButtonGroup expands pressed segment and compresses neighbor on press', (tester) async {
      var selected = 'a';
      await tester.pumpWidget(
        wrap(
          SizedBox(
            width: 300,
            child: StatefulBuilder(
              builder: (context, setState) => M3ExpressiveButtonGroup<String>(
                selected: selected,
                onSelected: (v) => setState(() => selected = v),
                items: const [
                  M3ExpressiveGroupItem(key: Key('seg-a'), value: 'a', label: 'Alpha'),
                  M3ExpressiveGroupItem(key: Key('seg-b'), value: 'b', label: 'Beta'),
                ],
              ),
            ),
          ),
        ),
      );

      final beforeA = tester.getRect(find.byKey(const Key('seg-a'))).width;
      final beforeB = tester.getRect(find.byKey(const Key('seg-b'))).width;
      expect(beforeA, closeTo(beforeB, 0.5));

      final gesture = await tester.startGesture(tester.getCenter(find.byKey(const Key('seg-a'))));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 140));

      final pressedA = tester.getRect(find.byKey(const Key('seg-a'))).width;
      final compressedB = tester.getRect(find.byKey(const Key('seg-b'))).width;
      expect(pressedA, greaterThan(beforeA + 8));
      expect(compressedB, lessThan(beforeB - 8));

      await gesture.up();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('seg-b')));
      await tester.pumpAndSettle();
      expect(selected, 'b');
    });

    testWidgets('M3ExpressiveSplitButton triggers primary and menu actions independently', (tester) async {
      var primaryCount = 0;
      var menuCount = 0;
      var expanded = false;
      await tester.pumpWidget(
        wrap(
          StatefulBuilder(
            builder: (context, setState) => M3ExpressiveSplitButton(
              label: 'Gpt 6.2 Sol',
              expanded: expanded,
              onPrimaryTap: () => primaryCount++,
              onMenuTap: () => setState(() {
                menuCount++;
                expanded = !expanded;
              }),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Gpt 6.2 Sol'));
      await tester.pumpAndSettle();
      expect(primaryCount, 1);
      expect(menuCount, 0);

      await tester.tap(find.byIcon(Icons.keyboard_arrow_down_rounded));
      await tester.pumpAndSettle();
      expect(menuCount, 1);
      expect(expanded, isTrue);
    });

    testWidgets('M3ExpressiveFloatingToolbar renders horizontal and vertical pill containers', (tester) async {
      await tester.pumpWidget(
        wrap(
          const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              M3ExpressiveFloatingToolbar(
                axis: Axis.horizontal,
                children: [Icon(Icons.edit), Icon(Icons.draw)],
              ),
              SizedBox(height: 12),
              M3ExpressiveFloatingToolbar(
                axis: Axis.vertical,
                vibrant: true,
                children: [Icon(Icons.menu), Icon(Icons.search)],
              ),
            ],
          ),
          brightness: Brightness.dark,
        ),
      );
      expect(find.byType(M3ExpressiveFloatingToolbar), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('M3ExpressiveWavyProgress animates continuously and collapses under reduced motion', (tester) async {
      await tester.pumpWidget(
        wrap(const SizedBox(width: 240, child: M3ExpressiveWavyProgress(active: true))),
      );
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.byType(M3ExpressiveWavyProgress), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        wrap(const SizedBox(width: 240, child: M3ExpressiveWavyProgress(active: true)), disableAnimations: true),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Pure-orb BrandMark renders circular ClipOval and breathing float cleanly', (tester) async {
      await tester.pumpWidget(
        wrap(const BrandMark(size: 64, tile: true, breathing: true)),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(ClipOval), findsOneWidget);
      expect(find.byType(ClipRRect), findsNothing);
      expect(tester.takeException(), isNull);
    });

    test('Android 17 M3E ThemeData configures slider, switch, checkbox, radio & rail tokens', () {
      for (final theme in [
        buildLightTheme(accent: AppAccent.expressive, fluid: true),
        buildDarkTheme(accent: AppAccent.expressive, fluid: true),
      ]) {
        // ignore: deprecated_member_use
        expect(theme.sliderTheme.year2023, isFalse);
        // ignore: deprecated_member_use
        expect(theme.progressIndicatorTheme.year2023, isFalse);
        expect(theme.switchTheme.thumbIcon!.resolve({WidgetState.selected}), isNotNull);
        expect(theme.switchTheme.thumbIcon!.resolve({}), isNull);
        expect(theme.switchTheme.trackOutlineColor!.resolve({WidgetState.selected}), Colors.transparent);
        expect(theme.switchTheme.trackOutlineColor!.resolve({})!.a, greaterThan(0.5));
        expect(theme.checkboxTheme.shape, isA<RoundedSuperellipseBorder>());
        expect(theme.radioTheme.fillColor, isNotNull);
        expect(theme.navigationRailTheme.indicatorShape, isA<StadiumBorder>());
      }
    });
  });
}
