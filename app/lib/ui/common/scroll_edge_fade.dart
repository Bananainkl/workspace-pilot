// Soft edges on a sheet's scrolling body: an edge fades only while there is
// more to scroll past it, so content at rest is never dimmed.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

class ScrollEdgeFade extends StatefulWidget {
  const ScrollEdgeFade({super.key, required this.child, this.surfaceColor});

  final Widget child;

  /// Optional opaque sheet color behind the list. When provided, edge fades are
  /// painted as direct gradient overlays with zero offscreen `SaveLayer` passes.
  final Color? surfaceColor;

  /// How deep an edge fades once there is that much more past it.
  static const extent = 12.0;

  @override
  State<ScrollEdgeFade> createState() => _ScrollEdgeFadeState();
}

class _ScrollEdgeFadeState extends State<ScrollEdgeFade> {
  double _top = 0;
  double _bottom = 0;

  bool _onScroll(ScrollMetrics metrics, int depth) {
    if (depth != 0 || metrics.axis != Axis.vertical) return false;
    final top = (metrics.extentBefore.clamp(0.0, ScrollEdgeFade.extent) * 2).roundToDouble() / 2;
    final bottom = (metrics.extentAfter.clamp(0.0, ScrollEdgeFade.extent) * 2).roundToDouble() / 2;
    if (top != _top || bottom != _bottom) {
      setState(() {
        _top = top;
        _bottom = bottom;
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => NotificationListener<ScrollMetricsNotification>(
    onNotification: (n) => _onScroll(n.metrics, n.depth),
    child: NotificationListener<ScrollNotification>(
      onNotification: (n) => _onScroll(n.metrics, n.depth),
      // Always in the tree: the child keeps its state as the edges change.
      child: _EdgeFadeBox(
        top: _top,
        bottom: _bottom,
        surfaceColor: widget.surfaceColor,
        child: widget.child,
      ),
    ),
  );
}

class _EdgeFadeBox extends SingleChildRenderObjectWidget {
  const _EdgeFadeBox({
    required this.top,
    required this.bottom,
    required this.surfaceColor,
    required super.child,
  });

  final double top;
  final double bottom;
  final Color? surfaceColor;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderEdgeFade(top, bottom, surfaceColor);

  @override
  void updateRenderObject(BuildContext context, _RenderEdgeFade renderObject) {
    renderObject.update(top: top, bottom: bottom, surfaceColor: surfaceColor);
  }
}

class _RenderEdgeFade extends RenderProxyBox {
  _RenderEdgeFade(this._top, this._bottom, this._surfaceColor);

  double _top;
  double _bottom;
  Color? _surfaceColor;

  bool get _needsMaskCompositing => _surfaceColor == null && (_top > 0 || _bottom > 0);

  void update({
    required double top,
    required double bottom,
    required Color? surfaceColor,
  }) {
    if (_top == top && _bottom == bottom && _surfaceColor == surfaceColor) return;
    final wasCompositing = _needsMaskCompositing;
    _top = top;
    _bottom = bottom;
    _surfaceColor = surfaceColor;
    if (wasCompositing != _needsMaskCompositing) {
      markNeedsCompositingBitsUpdate();
    }
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _needsMaskCompositing && child != null;

  @override
  ShaderMaskLayer? get layer => super.layer as ShaderMaskLayer?;

  @override
  void paint(PaintingContext context, Offset offset) {
    final c = child;
    if (c == null) {
      layer = null;
      return;
    }
    final surface = _surfaceColor;
    if (surface != null) {
      layer = null;
      context.paintChild(c, offset);
      if (_top <= 0 && _bottom <= 0 || size.isEmpty) return;
      final canvas = context.canvas;
      final transparent = surface.withValues(alpha: 0);
      if (_top > 0) {
        final topHeight = math.min(_top, size.height);
        final rect = Rect.fromLTWH(offset.dx, offset.dy, size.width, topHeight);
        canvas.drawRect(
          rect,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [surface, transparent],
            ).createShader(rect),
        );
      }
      if (_bottom > 0) {
        final bottomHeight = math.min(_bottom, size.height);
        final rect = Rect.fromLTWH(offset.dx, offset.dy + size.height - bottomHeight, size.width, bottomHeight);
        canvas.drawRect(
          rect,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [transparent, surface],
            ).createShader(rect),
        );
      }
      return;
    }

    if (_top <= 0 && _bottom <= 0) {
      layer = null;
      context.paintChild(c, offset);
      return;
    }

    assert(needsCompositing);
    final h = size.height <= 0 ? 1.0 : size.height;
    final rect = Offset.zero & size;
    final shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        _top > 0 ? const Color(0x00000000) : const Color(0xFF000000),
        const Color(0xFF000000),
        const Color(0xFF000000),
        _bottom > 0 ? const Color(0x00000000) : const Color(0xFF000000),
      ],
      stops: [0, (_top / h).clamp(0.0, 0.5), 1 - (_bottom / h).clamp(0.0, 0.5), 1],
    ).createShader(rect);
    layer ??= ShaderMaskLayer();
    layer!
      ..shader = shader
      ..maskRect = offset & size
      ..blendMode = BlendMode.dstIn;
    context.pushLayer(layer!, super.paint, offset);
  }
}
