import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

/// Official Google Material 3 Expressive organic shape vocabulary.
///
/// Covers the core expressive silhouettes introduced in Material 3 Expressive:
/// geometric primitives ([circle], [squircle], [pill], [oval], [pentagon],
/// [slanted], [arch]) and scalloped/organic forms ([softBurst],
/// [cookie4Sided], [cookie7Sided], [cookie9Sided], [clover4Leaf]).
///
/// All shapes share a uniform 72-sample clockwise normalized contour starting
/// at 12 o'clock (`-π / 2`), enabling smooth, pop-free polygon-to-polygon
/// morphing between any two [M3ShapeKind] values.
enum M3ShapeKind {
  circle,
  squircle,
  pill,
  softBurst,
  cookie9Sided,
  pentagon,
  oval,
  cookie7Sided,
  cookie4Sided,
  clover4Leaf,
  slanted,
  arch,
}

/// Parametric geometry builder and smooth morph engine for [M3ShapeKind].
abstract final class M3ExpressiveGeometry {
  /// Number of uniformly distributed contour vertices per shape.
  static const int sampleCount = 72;

  /// Official 7-shape morph sequence for Material 3 Expressive
  /// `LoadingIndicator`: SoftBurst → Cookie9Sided → Pentagon → Pill →
  /// Cookie7Sided → Cookie4Sided → Oval.
  static const List<M3ShapeKind> loadingMorphSequence = [
    M3ShapeKind.softBurst,
    M3ShapeKind.cookie9Sided,
    M3ShapeKind.pentagon,
    M3ShapeKind.pill,
    M3ShapeKind.cookie7Sided,
    M3ShapeKind.cookie4Sided,
    M3ShapeKind.oval,
  ];

  /// Samples [count] clockwise unit-space points (`[-1, 1] × [-1, 1]`) for
  /// [kind] starting at `-π / 2` (12 o'clock).
  static List<Offset> sampleUnit(M3ShapeKind kind, {int count = sampleCount}) {
    final pts = List<Offset>.filled(count, Offset.zero);
    for (var i = 0; i < count; i++) {
      final theta = -math.pi / 2 + (2 * math.pi * i) / count;
      pts[i] = _pointAt(kind, theta);
    }
    return pts;
  }

  static Offset _pointAt(M3ShapeKind kind, double theta) {
    final cosT = math.cos(theta);
    final sinT = math.sin(theta);
    switch (kind) {
      case M3ShapeKind.circle:
        return Offset(cosT, sinT);

      case M3ShapeKind.squircle:
        // Superellipse |x|^n + |y|^n = 1 with n = 3.6 (continuous curvature).
        return _superellipse(cosT, sinT, 3.6);

      case M3ShapeKind.pill:
        // Vertical/aspect-neutral expressive capsule (slight elongation for morphing).
        final p = _superellipse(cosT, sinT, 3.2);
        return Offset(p.dx * 0.72, p.dy * 1.0);

      case M3ShapeKind.oval:
        return Offset(cosT * 0.84, sinT * 0.98);

      case M3ShapeKind.softBurst:
        // 10-petal soft star burst (smooth rounded tips & valleys).
        final r = 0.86 + 0.14 * math.cos(10 * (theta + math.pi / 2));
        return Offset(r * cosT, r * sinT);

      case M3ShapeKind.cookie9Sided:
        // 9-sided rounded scalloped cookie.
        final r = 0.90 + 0.10 * math.cos(9 * (theta + math.pi / 2));
        return Offset(r * cosT, r * sinT);

      case M3ShapeKind.cookie7Sided:
        // 7-sided expressive scalloped cookie.
        final r = 0.89 + 0.11 * math.cos(7 * (theta + math.pi / 2));
        return Offset(r * cosT, r * sinT);

      case M3ShapeKind.cookie4Sided:
        // 4-sided plush cookie / rounded cushion star.
        final r = 0.85 + 0.15 * math.cos(4 * (theta + math.pi / 4));
        return Offset(r * cosT, r * sinT);

      case M3ShapeKind.clover4Leaf:
        // 4-leaf clover: deeper diagonal lobes, soft cinched waist.
        final lobe = math.cos(4 * (theta + math.pi / 4));
        final r = 0.78 + 0.22 * (lobe >= 0 ? math.pow(lobe, 0.75) : -math.pow(-lobe, 1.15));
        return Offset(r * cosT, r * sinT);

      case M3ShapeKind.pentagon:
        // Smooth rounded regular pentagon (5 vertices, 1st at top).
        final a = theta + math.pi / 2;
        final sector = 2 * math.pi / 5;
        final local = ((a % sector) + sector) % sector - sector / 2;
        final polyR = math.cos(math.pi / 5) / math.cos(local);
        // Blend 72% polygon + 28% circle so corners stay authentically M3E rounded.
        final r = (0.72 * polyR + 0.28) * 0.96;
        return Offset(r * cosT, r * sinT);

      case M3ShapeKind.slanted:
        // Rounded parallelogram slanted +12° horizontally.
        final p = _superellipse(cosT, sinT, 4.0);
        final x = (p.dx * 0.84 - p.dy * 0.16).clamp(-1.0, 1.0);
        return Offset(x, p.dy * 0.94);

      case M3ShapeKind.arch:
        // Architectural arch: semi-circular top, soft rounded-square bottom.
        if (sinT <= 0) {
          return Offset(cosT * 0.96, sinT * 0.96);
        }
        final sq = _superellipse(cosT, sinT, 5.0);
        return Offset(sq.dx * 0.96, sq.dy * 0.96);
    }
  }

  static Offset _superellipse(double cosT, double sinT, double n) {
    final exp = 2.0 / n;
    final x = cosT.sign * math.pow(cosT.abs(), exp).toDouble();
    final y = sinT.sign * math.pow(sinT.abs(), exp).toDouble();
    return Offset(x, y);
  }

  /// Builds a closed smooth Catmull-Rom cubic Bezier [Path] fitted to [rect].
  static Path buildPath(
    M3ShapeKind kind,
    Rect rect, {
    double rotationRadians = 0.0,
    double inset = 0.0,
  }) => buildMorphedPath(
    kind,
    kind,
    0.0,
    rect,
    rotationRadians: rotationRadians,
    inset: inset,
  );

  /// Builds a smooth polygon-to-polygon morphed [Path] interpolating [from] →
  /// [to] at factor [t] (unclamped `t` allowed for organic spring overshoot!).
  static Path buildMorphedPath(
    M3ShapeKind from,
    M3ShapeKind to,
    double t,
    Rect rect, {
    double rotationRadians = 0.0,
    double inset = 0.0,
  }) {
    final deflated = inset == 0.0 ? rect : rect.deflate(inset);
    if (deflated.isEmpty) return Path();
    if (from == to && from == M3ShapeKind.circle && rotationRadians == 0.0) {
      return Path()..addOval(deflated);
    }

    final ptsA = _cachedUnit(from);
    final ptsB = from == to ? ptsA : _cachedUnit(to);
    final n = ptsA.length;

    final cx = deflated.center.dx;
    final cy = deflated.center.dy;
    final rx = deflated.width / 2;
    final ry = deflated.height / 2;
    final cosR = rotationRadians == 0.0 ? 1.0 : math.cos(rotationRadians);
    final sinR = rotationRadians == 0.0 ? 0.0 : math.sin(rotationRadians);

    final useScratch = n == sampleCount;
    final xs = useScratch ? _scratchX : Float64List(n);
    final ys = useScratch ? _scratchY : Float64List(n);
    for (var i = 0; i < n; i++) {
      final a = ptsA[i];
      final b = ptsB[i];
      final ux = a.dx + (b.dx - a.dx) * t;
      final uy = a.dy + (b.dy - a.dy) * t;
      final rotX = ux * cosR - uy * sinR;
      final rotY = ux * sinR + uy * cosR;
      xs[i] = cx + rotX * rx;
      ys[i] = cy + rotY * ry;
    }

    // Closed Catmull-Rom to cubic Bezier conversion (tension = 1/6) with zero per-vertex Offset allocations.
    final path = Path()..moveTo(xs[0], ys[0]);
    for (var i = 0; i < n; i++) {
      final i0 = i == 0 ? n - 1 : i - 1;
      final i2 = i + 1 == n ? 0 : i + 1;
      final i3 = i + 2 >= n ? i + 2 - n : i + 2;
      final cp1x = xs[i] + (xs[i2] - xs[i0]) / 6.0;
      final cp1y = ys[i] + (ys[i2] - ys[i0]) / 6.0;
      final cp2x = xs[i2] - (xs[i3] - xs[i]) / 6.0;
      final cp2y = ys[i2] - (ys[i3] - ys[i]) / 6.0;
      path.cubicTo(cp1x, cp1y, cp2x, cp2y, xs[i2], ys[i2]);
    }
    path.close();
    return path;
  }

  static final Float64List _scratchX = Float64List(sampleCount);
  static final Float64List _scratchY = Float64List(sampleCount);

  static final Map<M3ShapeKind, List<Offset>> _unitCache = {
    for (final kind in M3ShapeKind.values) kind: sampleUnit(kind),
  };

  static List<Offset> _cachedUnit(M3ShapeKind kind) => _unitCache[kind]!;
}

/// An [OutlinedBorder] representing any Material 3 Expressive organic shape
/// (or a mid-morph blend between two [M3ShapeKind] shapes).
///
/// Implements [lerpFrom] and [lerpTo] so [AnimatedContainer], [Material], and
/// [ButtonStyle.shape] can seamlessly morph between expressive shapes on
/// spring curves.
class M3ExpressiveShapeBorder extends OutlinedBorder {
  const M3ExpressiveShapeBorder({
    required this.kind,
    this.morphTo,
    this.morphProgress = 0.0,
    this.rotationRadians = 0.0,
    super.side = BorderSide.none,
  });

  final M3ShapeKind kind;
  final M3ShapeKind? morphTo;
  final double morphProgress;
  final double rotationRadians;

  @override
  M3ExpressiveShapeBorder copyWith({
    BorderSide? side,
    M3ShapeKind? kind,
    M3ShapeKind? morphTo,
    double? morphProgress,
    double? rotationRadians,
  }) => M3ExpressiveShapeBorder(
    kind: kind ?? this.kind,
    morphTo: morphTo ?? this.morphTo,
    morphProgress: morphProgress ?? this.morphProgress,
    rotationRadians: rotationRadians ?? this.rotationRadians,
    side: side ?? this.side,
  );

  @override
  ShapeBorder scale(double t) => M3ExpressiveShapeBorder(
    kind: kind,
    morphTo: morphTo,
    morphProgress: morphProgress,
    rotationRadians: rotationRadians,
    side: side.scale(t),
  );

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) {
    if (a is M3ExpressiveShapeBorder) {
      return M3ExpressiveShapeBorder(
        kind: a.kind,
        morphTo: kind,
        morphProgress: t,
        rotationRadians: lerpDouble(a.rotationRadians, rotationRadians, t) ?? rotationRadians,
        side: BorderSide.lerp(a.side, side, t),
      );
    }
    if (a is CircleBorder) {
      return M3ExpressiveShapeBorder(
        kind: M3ShapeKind.circle,
        morphTo: kind,
        morphProgress: t,
        rotationRadians: rotationRadians * t,
        side: BorderSide.lerp(a.side, side, t),
      );
    }
    if (a is StadiumBorder) {
      return M3ExpressiveShapeBorder(
        kind: M3ShapeKind.pill,
        morphTo: kind,
        morphProgress: t,
        rotationRadians: rotationRadians * t,
        side: BorderSide.lerp(a.side, side, t),
      );
    }
    return super.lerpFrom(a, t);
  }

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) {
    if (b is M3ExpressiveShapeBorder) {
      return M3ExpressiveShapeBorder(
        kind: kind,
        morphTo: b.kind,
        morphProgress: t,
        rotationRadians: lerpDouble(rotationRadians, b.rotationRadians, t) ?? rotationRadians,
        side: BorderSide.lerp(side, b.side, t),
      );
    }
    if (b is CircleBorder) {
      return M3ExpressiveShapeBorder(
        kind: kind,
        morphTo: M3ShapeKind.circle,
        morphProgress: t,
        rotationRadians: rotationRadians * (1 - t),
        side: BorderSide.lerp(side, b.side, t),
      );
    }
    if (b is StadiumBorder) {
      return M3ExpressiveShapeBorder(
        kind: kind,
        morphTo: M3ShapeKind.pill,
        morphProgress: t,
        rotationRadians: rotationRadians * (1 - t),
        side: BorderSide.lerp(side, b.side, t),
      );
    }
    return super.lerpTo(b, t);
  }

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => M3ExpressiveGeometry.buildMorphedPath(
    kind,
    morphTo ?? kind,
    morphTo == null ? 0.0 : morphProgress,
    rect,
    rotationRadians: rotationRadians,
  );

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => M3ExpressiveGeometry.buildMorphedPath(
    kind,
    morphTo ?? kind,
    morphTo == null ? 0.0 : morphProgress,
    rect,
    rotationRadians: rotationRadians,
    inset: side.strokeInset,
  );

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (side.style == BorderStyle.none || side.width <= 0) return;
    final path = M3ExpressiveGeometry.buildMorphedPath(
      kind,
      morphTo ?? kind,
      morphTo == null ? 0.0 : morphProgress,
      rect,
      rotationRadians: rotationRadians,
      inset: side.width / 2,
    );
    canvas.drawPath(path, side.toPaint());
  }

  @override
  bool operator ==(Object other) =>
      other is M3ExpressiveShapeBorder &&
      other.kind == kind &&
      other.morphTo == morphTo &&
      other.morphProgress == morphProgress &&
      other.rotationRadians == rotationRadians &&
      other.side == side;

  @override
  int get hashCode => Object.hash(kind, morphTo, morphProgress, rotationRadians, side);
}

/// Custom painter rendering a continuously morphing expressive shape, used by
/// [M3ExpressiveLoadingIndicator] and animated organic badges.
class M3ShapeMorphPainter extends CustomPainter {
  const M3ShapeMorphPainter({
    required this.from,
    required this.to,
    required this.progress,
    required this.color,
    this.rotationRadians = 0.0,
    this.strokeColor,
    this.strokeWidth = 0.0,
  });

  final M3ShapeKind from;
  final M3ShapeKind to;
  final double progress;
  final Color color;
  final double rotationRadians;
  final Color? strokeColor;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final path = M3ExpressiveGeometry.buildMorphedPath(
      from,
      to,
      progress,
      rect,
      rotationRadians: rotationRadians,
      inset: strokeWidth > 0 ? strokeWidth / 2 : 0.0,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );
    if (strokeColor != null && strokeWidth > 0) {
      canvas.drawPath(
        path,
        Paint()
          ..color = strokeColor!
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..isAntiAlias = true,
      );
    }
  }

  @override
  bool shouldRepaint(M3ShapeMorphPainter old) =>
      old.from != from ||
      old.to != to ||
      old.progress != progress ||
      old.color != color ||
      old.rotationRadians != rotationRadians ||
      old.strokeColor != strokeColor ||
      old.strokeWidth != strokeWidth;
}
