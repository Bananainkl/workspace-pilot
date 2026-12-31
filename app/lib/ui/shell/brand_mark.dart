import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../state/app_info.dart';
import '../theme/theme.dart';

/// The Workspace Pilot emblem: pure floating optical glass orb with S-curve dispersion horizon.
///
/// Inside the app, the orb itself is the sole visual core (no redundant dark
/// square tile backdrop); OS home screens use the adaptive launcher icon
/// (`mipmap-*/ic_launcher*.png`, `drawable/ic_launcher_monochrome.xml`) and
/// iOS `AppIcon-1024.png`.
class BrandMark extends StatelessWidget {
  const BrandMark({
    super.key,
    this.size = 28,
    this.color,
    this.tile = false,
    this.breathing = false,
  });

  /// Diameter of the floating optical orb or height of the monochrome glyph.
  final double size;

  /// A flat tint instead of the full-colour optical orb. Ignored when [tile] is true.
  final Color? color;

  /// Elevates the floating orb with a deeper circular ambient shadow (hero, splash, about).
  final bool tile;

  /// Gentle organic breathing float (hero / launch surfaces; off under reduced motion).
  final bool breathing;

  /// Width / height ratio (1:1 circular orb).
  static const aspect = 1.0;

  /// Visual optical centre of the orb emblem.
  static const visualCentre = Offset(0.5, 0.5);

  /// Optical offset to centre a mark of [size].
  static Offset opticalShift(double size) => Offset.zero;

  @override
  Widget build(BuildContext context) {
    final isMono = !tile && color != null;
    if (isMono) {
      return Semantics(
        label: AppInfo.wordmark,
        image: true,
        child: CustomPaint(
          size: Size.square(size),
          painter: _WorkspacePilotMonochromePainter(color!),
        ),
      );
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final decodePx = (size * MediaQuery.devicePixelRatioOf(context)).round().clamp(64, 512);
    Widget orb = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: tile
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.20),
                  blurRadius: size * 0.34,
                  spreadRadius: -size * 0.04,
                  offset: Offset(0, size * 0.12),
                ),
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.22 : 0.08),
                  blurRadius: size * 0.10,
                  offset: Offset(0, size * 0.03),
                ),
              ]
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.26 : 0.14),
                  blurRadius: size * 0.18,
                  spreadRadius: -size * 0.03,
                  offset: Offset(0, size * 0.05),
                ),
              ],
      ),
      child: ClipOval(
        child: Image.asset(
          'assets/brand/workspace_pilot_icon_glyph.png',
          width: size,
          height: size,
          cacheWidth: decodePx,
          cacheHeight: decodePx,
          gaplessPlayback: true,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
          errorBuilder: (_, _, _) => CustomPaint(
            size: Size.square(size),
            painter: const _WorkspacePilotFallbackOrbPainter(),
          ),
        ),
      ),
    );

    if (breathing) {
      orb = _BreathingOrb(child: orb);
    }

    return Semantics(
      label: AppInfo.wordmark,
      image: true,
      child: orb,
    );
  }
}

/// Subtle organic floating breath for the optical glass orb on Hero/Launch surfaces.
class _BreathingOrb extends StatefulWidget {
  const _BreathingOrb({required this.child});

  final Widget child;

  @override
  State<_BreathingOrb> createState() => _BreathingOrbState();
}

class _BreathingOrbState extends State<_BreathingOrb> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3600),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduced(context)) {
      _ctrl
        ..stop()
        ..value = 0;
    } else if (!_ctrl.isAnimating) {
      _ctrl.repeat();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduced(context)) return widget.child;
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _ctrl,
        child: widget.child,
        builder: (context, child) {
          final wave = math.sin(_ctrl.value * 2 * math.pi);
          final scale = 1.0 + 0.022 * wave;
          final dy = -2.2 * wave;
          return Transform(
            alignment: Alignment.center,
            transform: Matrix4.identity()
              ..translateByDouble(0.0, dy, 0.0, 1.0)
              ..scaleByDouble(scale, scale, 1.0, 1.0),
            child: child,
          );
        },
      ),
    );
  }
}

class _WorkspacePilotMonochromePainter extends CustomPainter {
  const _WorkspacePilotMonochromePainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 108, size.height / 108);
    _drawMonolineCat(canvas, color);
    canvas.restore();
  }

  static void _drawMonolineCat(Canvas canvas, Color color) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 5.4;

    final body = Path()
      ..moveTo(31, 41)
      ..lineTo(35, 19)
      ..lineTo(48, 31)
      ..cubicTo(52, 30, 56, 30, 60, 31)
      ..lineTo(73, 19)
      ..lineTo(77, 41)
      ..cubicTo(81, 47, 82, 54, 80, 61)
      ..cubicTo(82, 74, 76, 89, 63, 91)
      ..lineTo(44, 91)
      ..cubicTo(32, 89, 27, 74, 29, 61)
      ..cubicTo(27, 54, 28, 47, 31, 41)
      ..close();
    canvas.drawPath(body, stroke);

    final eyes = Path()
      ..moveTo(41, 49)
      ..cubicTo(43.5, 52.5, 47.5, 52.5, 50, 49)
      ..moveTo(58, 49)
      ..cubicTo(60.5, 52.5, 64.5, 52.5, 67, 49);
    canvas.drawPath(eyes, stroke..strokeWidth = 4.6);

    final tail = Path()
      ..moveTo(76, 84)
      ..cubicTo(88, 80, 90, 67, 83, 60);
    canvas.drawPath(tail, stroke..strokeWidth = 5.0);
  }

  @override
  bool shouldRepaint(_WorkspacePilotMonochromePainter old) => old.color != color;
}

class _WorkspacePilotFallbackOrbPainter extends CustomPainter {
  const _WorkspacePilotFallbackOrbPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..color = const Color(0xFFF6F6F3));
    canvas.save();
    canvas.scale(size.width / 108, size.height / 108);
    _WorkspacePilotMonochromePainter._drawMonolineCat(canvas, const Color(0xFF18191D));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// The glyph and a wordmark on one line.
///
/// Everything follows the word's size (0.95 × [height] by default, times the app's
/// text scale):
/// - the glyph is [glyphScale] × the word's size tall;
/// - its visual centre ([BrandMark.visualCentre]) sits on the centre of the word's
///   main band: the x-height for a lowercase word, the cap height for capitals;
/// - [gapScale] × the word's size separates the glyph's ink from the word.
class BrandLockup extends StatelessWidget {
  const BrandLockup({
    super.key,
    this.height = 20,
    this.fontSize,
    this.label = AppInfo.wordmark,
    this.color,
    this.glyphColor,
  });

  /// The lockup's size; the word is set at 0.95 × this unless [fontSize] is given.
  final double height;

  /// The word's size, overriding the one derived from [height].
  final double? fontSize;

  final String label;

  /// The word's colour (default: onSurface).
  final Color? color;

  /// A flat glyph tint instead of the colour glyph.
  final Color? glyphColor;

  /// Glyph height / word size.
  static const glyphScale = 1.25;

  /// Gap between the glyph and the word / word size.
  static const gapScale = 0.36;

  /// x-height and cap height of the system sans, in ems (Roboto: 1082 and 1456 of
  /// 2048 units).
  static const xHeight = 0.528;
  static const capHeight = 0.711;

  /// Height above the baseline of the line the glyph centres on, for [label] set at
  /// [size].
  static double centreRise(String label, double size) =>
      (label.contains(RegExp('[a-z]')) ? xHeight : capHeight) * size / 2;

  /// Where the word starts, from the lockup's left edge, for a word drawn at [size]
  /// (after text scaling): glyph width + gap.
  static double wordInset(double size) => size * glyphScale * BrandMark.aspect + size * gapScale;

  double get _size => fontSize ?? height * 0.95;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // The word's drawn size: the glyph and the gap scale with the text.
    final drawn = MediaQuery.textScalerOf(context).scale(_size);
    final glyph = drawn * glyphScale;
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        _GlyphBaseline(
          // A baseline this far below the glyph's top puts its visual centre on the
          // word's x-height (or cap-height) centre when the row aligns baselines.
          baseline: glyph * BrandMark.visualCentre.dy + centreRise(label, drawn),
          child: BrandMark(size: glyph, color: glyphColor),
        ),
        SizedBox(width: drawn * gapScale),
        Text(
          label,
          style: AppType.wordmark(size: _size, color: color ?? scheme.onSurface),
        ),
      ],
    );
  }
}

/// Reports [baseline] as its child's alphabetic baseline.
class _GlyphBaseline extends SingleChildRenderObjectWidget {
  const _GlyphBaseline({required this.baseline, required super.child});

  final double baseline;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderGlyphBaseline(baseline);

  @override
  void updateRenderObject(BuildContext context, _RenderGlyphBaseline renderObject) {
    renderObject.baseline = baseline;
  }
}

class _RenderGlyphBaseline extends RenderProxyBox {
  _RenderGlyphBaseline(this._baseline);

  double _baseline;

  set baseline(double value) {
    if (value == _baseline) return;
    _baseline = value;
    markNeedsLayout();
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) => _baseline;

  @override
  double? computeDryBaseline(BoxConstraints constraints, TextBaseline baseline) => _baseline;
}
