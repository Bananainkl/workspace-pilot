import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../common/m3e_components.dart';
import '../theme/theme.dart';

/// Drawing tools tailored for Xiaomi Focus Pen Pro & Apple Pencil.
enum StylusTool { pen, highlighter, boxCallout, eraser }

@immutable
class StylusSample {
  const StylusSample({required this.point, required this.pressure});

  final Offset point;
  final double pressure;
}

@immutable
class StylusStroke {
  const StylusStroke({
    required this.tool,
    required this.color,
    required this.baseWidth,
    required this.samples,
  });

  final StylusTool tool;
  final Color color;
  final double baseWidth;
  final List<StylusSample> samples;

  Rect get bounds {
    if (samples.isEmpty) return Rect.zero;
    var minX = samples.first.point.dx;
    var maxX = minX;
    var minY = samples.first.point.dy;
    var maxY = minY;
    for (final s in samples) {
      if (s.point.dx < minX) minX = s.point.dx;
      if (s.point.dx > maxX) maxX = s.point.dx;
      if (s.point.dy < minY) minY = s.point.dy;
      if (s.point.dy > maxY) maxY = s.point.dy;
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }
}

/// Output delivered back to Chat / Agent when the user finishes annotating.
@immutable
class StylusAnnotationResult {
  const StylusAnnotationResult({
    required this.pngBytes,
    required this.normalizedRegions,
    required this.note,
  });

  final Uint8List pngBytes;
  final List<Map<String, Object>> normalizedRegions;
  final String note;

  /// Ready-to-send prompt metadata describing highlighted / circled regions.
  String toAgentPrompt({bool isZh = true}) {
    final buffer = StringBuffer();
    if (note.trim().isNotEmpty) {
      buffer.writeln(note.trim());
    } else {
      buffer.writeln(
        isZh
            ? '请根据我用触控笔标注的区域进行分析或执行操作：'
            : 'Analyze or act on the regions I annotated with the stylus:',
      );
    }
    if (normalizedRegions.isNotEmpty) {
      buffer.writeln();
      buffer.writeln('```json');
      buffer.writeln(const JsonEncoder.withIndent('  ').convert({'annotatedRegions': normalizedRegions}));
      buffer.writeln('```');
    }
    return buffer.toString().trim();
  }
}

/// Low-latency Focus Pen Pro / Apple Pencil screenshot & canvas annotation studio.
///
/// Features:
/// - Pressure-sensitive strokes (`pressure` normalized across stylus range)
/// - Stylus hover reticle (`PointerDeviceKind.stylus`)
/// - Secondary stylus barrel button cycles tool (Pen -> Box -> Highlighter -> Eraser)
/// - Palm rejection mode (ignores `PointerDeviceKind.touch` strokes while keeping stylus/mouse active)
/// - Exports flattened 2x PNG + normalized bounding-box JSON for direct AI dispatch
class AnnotateCanvasPage extends StatefulWidget {
  const AnnotateCanvasPage({
    super.key,
    this.backgroundImageBytes,
    this.initialNote = '',
  });

  final Uint8List? backgroundImageBytes;
  final String initialNote;

  static Future<StylusAnnotationResult?> open(
    BuildContext context, {
    Uint8List? backgroundImageBytes,
    String initialNote = '',
  }) => Navigator.of(context).push<StylusAnnotationResult>(
    MaterialPageRoute<StylusAnnotationResult>(
      builder: (_) => AnnotateCanvasPage(
        backgroundImageBytes: backgroundImageBytes,
        initialNote: initialNote,
      ),
    ),
  );

  @override
  State<AnnotateCanvasPage> createState() => _AnnotateCanvasPageState();
}

class _AnnotateCanvasPageState extends State<AnnotateCanvasPage> {
  final _repaintKey = GlobalKey();
  final _noteController = TextEditingController();
  final List<StylusStroke> _strokes = [];
  final List<StylusStroke> _redo = [];

  StylusTool _tool = StylusTool.pen;
  bool _stylusOnlyPalmRejection = false;
  StylusStroke? _activeStroke;
  Offset? _hoverPosition;
  Size _canvasSize = Size.zero;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _noteController.text = widget.initialNote;
  }

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  bool _acceptsPointer(PointerEvent event) {
    if (!_stylusOnlyPalmRejection) return true;
    return event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus ||
        event.kind == PointerDeviceKind.mouse ||
        event.kind == PointerDeviceKind.trackpad;
  }

  double _normalizedPressure(PointerEvent event) {
    final span = event.pressureMax - event.pressureMin;
    if (span <= 0) return 0.55;
    return ((event.pressure - event.pressureMin) / span).clamp(0.15, 1.0);
  }

  void _cycleTool() {
    const order = [StylusTool.pen, StylusTool.boxCallout, StylusTool.highlighter, StylusTool.eraser];
    final next = order[(order.indexOf(_tool) + 1) % order.length];
    setState(() => _tool = next);
  }

  void _onPointerDown(PointerDownEvent event) {
    if (!_acceptsPointer(event)) return;
    // Focus Pen Pro secondary / barrel button cycles drawing tool cleanly.
    if (event.kind == PointerDeviceKind.stylus && (event.buttons & kSecondaryStylusButton) != 0) {
      _cycleTool();
      return;
    }
    final effectiveTool = event.kind == PointerDeviceKind.invertedStylus ? StylusTool.eraser : _tool;
    if (effectiveTool == StylusTool.eraser) {
      _eraseNear(event.localPosition);
      return;
    }
    final tokens = WorkbenchTokens.of(context);
    final color = switch (effectiveTool) {
      StylusTool.highlighter => tokens.stylusInkHighlight,
      _ => tokens.stylusInkPrimary,
    };
    final width = switch (effectiveTool) {
      StylusTool.highlighter => 18.0,
      StylusTool.boxCallout => 3.0,
      _ => 3.5,
    };
    setState(() {
      _redo.clear();
      _activeStroke = StylusStroke(
        tool: effectiveTool,
        color: color,
        baseWidth: width,
        samples: [StylusSample(point: event.localPosition, pressure: _normalizedPressure(event))],
      );
    });
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!_acceptsPointer(event)) return;
    if (_tool == StylusTool.eraser || event.kind == PointerDeviceKind.invertedStylus) {
      _eraseNear(event.localPosition);
      return;
    }
    final active = _activeStroke;
    if (active == null) return;
    final sample = StylusSample(point: event.localPosition, pressure: _normalizedPressure(event));
    setState(() {
      if (active.tool == StylusTool.boxCallout && active.samples.length >= 2) {
        _activeStroke = StylusStroke(
          tool: active.tool,
          color: active.color,
          baseWidth: active.baseWidth,
          samples: [active.samples.first, sample],
        );
      } else {
        _activeStroke = StylusStroke(
          tool: active.tool,
          color: active.color,
          baseWidth: active.baseWidth,
          samples: [...active.samples, sample],
        );
      }
    });
  }

  void _onPointerUp(PointerUpEvent event) {
    final active = _activeStroke;
    if (active == null) return;
    setState(() {
      _strokes.add(active);
      _activeStroke = null;
    });
  }

  void _eraseNear(Offset point) {
    const radius = 24.0;
    final before = _strokes.length;
    _strokes.removeWhere((s) => s.bounds.inflate(radius).contains(point));
    if (_strokes.length != before) setState(() {});
  }

  void _undo() {
    if (_strokes.isEmpty) return;
    setState(() => _redo.add(_strokes.removeLast()));
  }

  void _redoAction() {
    if (_redo.isEmpty) return;
    setState(() => _strokes.add(_redo.removeLast()));
  }

  Future<void> _exportAndReturn() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final boundary = _repaintKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 2.0);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null || !mounted) return;
      final w = math.max(_canvasSize.width, 1.0);
      final h = math.max(_canvasSize.height, 1.0);
      final regions = <Map<String, Object>>[
        for (var i = 0; i < _strokes.length; i++)
          () {
            final b = _strokes[i].bounds;
            return <String, Object>{
              'index': i + 1,
              'tool': _strokes[i].tool.name,
              'x': double.parse((b.left / w).clamp(0.0, 1.0).toStringAsFixed(4)),
              'y': double.parse((b.top / h).clamp(0.0, 1.0).toStringAsFixed(4)),
              'width': double.parse((b.width / w).clamp(0.0, 1.0).toStringAsFixed(4)),
              'height': double.parse((b.height / h).clamp(0.0, 1.0).toStringAsFixed(4)),
            };
          }(),
      ];
      Navigator.of(context).pop(
        StylusAnnotationResult(
          pngBytes: data.buffer.asUint8List(),
          normalizedRegions: regions,
          note: _noteController.text,
        ),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = WorkbenchTokens.of(context);
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    return Scaffold(
      backgroundColor: scheme.surface,
      appBar: AppBar(
        title: Text(isZh ? 'Focus Pen Pro 截图标注' : 'Focus Pen Annotate'),
        actions: [
          IconButton(
            tooltip: _stylusOnlyPalmRejection
                ? (isZh ? '仅触控笔绘制（已开防掌误触）' : 'Stylus only (palm rejection on)')
                : (isZh ? '手指/触控笔均可绘制' : 'Finger & stylus drawing'),
            onPressed: () => setState(() => _stylusOnlyPalmRejection = !_stylusOnlyPalmRejection),
            icon: Icon(
              _stylusOnlyPalmRejection ? Icons.edit_note_rounded : Icons.touch_app_rounded,
              color: _stylusOnlyPalmRejection ? scheme.primary : scheme.onSurfaceVariant,
            ),
          ),
          IconButton(
            tooltip: isZh ? '撤销' : 'Undo',
            onPressed: _strokes.isEmpty ? null : _undo,
            icon: const Icon(Icons.undo_rounded),
          ),
          IconButton(
            tooltip: isZh ? '重做' : 'Redo',
            onPressed: _redo.isEmpty ? null : _redoAction,
            icon: const Icon(Icons.redo_rounded),
          ),
          IconButton(
            tooltip: isZh ? '清空' : 'Clear',
            onPressed: _strokes.isEmpty ? null : () => setState(() => _strokes.clear()),
            icon: const Icon(Icons.delete_outline_rounded),
          ),
          const SizedBox(width: 4),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              onPressed: _exporting ? null : _exportAndReturn,
              icon: const Icon(Icons.send_rounded, size: 16),
              label: Text(isZh ? '发送给 Agent' : 'Send to Agent'),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          _ToolStrip(
            selected: _tool,
            onSelect: (t) => setState(() => _tool = t),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  _canvasSize = constraints.biggest;
                  return ClipRRect(
                    borderRadius: AppShape.radiusMd,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: tokens.surfaceElevated,
                        border: Border.all(color: tokens.borderStrong),
                        borderRadius: AppShape.radiusMd,
                      ),
                      child: MouseRegion(
                        onHover: (e) {
                          if (e.kind == PointerDeviceKind.stylus || e.kind == PointerDeviceKind.mouse) {
                            setState(() => _hoverPosition = e.localPosition);
                          }
                        },
                        onExit: (_) => setState(() => _hoverPosition = null),
                        child: Listener(
                          behavior: HitTestBehavior.opaque,
                          onPointerDown: _onPointerDown,
                          onPointerMove: _onPointerMove,
                          onPointerUp: _onPointerUp,
                          child: RepaintBoundary(
                            key: _repaintKey,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (widget.backgroundImageBytes != null)
                                  Image.memory(widget.backgroundImageBytes!, fit: BoxFit.contain)
                                else
                                  Center(
                                    child: Text(
                                      isZh
                                          ? '使用 Focus Pen Pro 或触控板在此圈选/批注草图\n笔侧键可快速切换工具'
                                          : 'Circle or annotate with Focus Pen Pro or trackpad\nUse the barrel button to switch tools',
                                      textAlign: TextAlign.center,
                                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                CustomPaint(
                                  painter: _StylusCanvasPainter(
                                    strokes: _strokes,
                                    activeStroke: _activeStroke,
                                    hoverPosition: _hoverPosition,
                                    hoverColor: tokens.focusRing,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: TextField(
                controller: _noteController,
                decoration: InputDecoration(
                  hintText: isZh
                      ? '补充给 Agent 的指令（例如：把红框里的按钮改成右对齐，或在虚拟屏中点击此位置）'
                      : 'Add instructions for Agent (e.g., align the boxed button right)',
                  prefixIcon: const Icon(Icons.draw_rounded),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ToolStrip extends StatelessWidget {
  const _ToolStrip({required this.selected, required this.onSelect});

  final StylusTool selected;
  final ValueChanged<StylusTool> onSelect;

  @override
  Widget build(BuildContext context) {
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Center(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: M3ExpressiveFloatingToolbar(
            padding: const EdgeInsets.all(6),
            children: [
              M3ExpressiveButtonGroup<StylusTool>(
                expand: false,
                height: 38,
                selected: selected,
                onSelected: onSelect,
                items: [
                  M3ExpressiveGroupItem(
                    value: StylusTool.pen,
                    icon: Icons.edit_rounded,
                    label: isZh ? '压感笔' : 'Pen',
                  ),
                  M3ExpressiveGroupItem(
                    value: StylusTool.boxCallout,
                    icon: Icons.crop_square_rounded,
                    label: isZh ? '框选标注' : 'Box',
                  ),
                  M3ExpressiveGroupItem(
                    value: StylusTool.highlighter,
                    icon: Icons.highlight_rounded,
                    label: isZh ? '荧光高亮' : 'Highlight',
                  ),
                  M3ExpressiveGroupItem(
                    value: StylusTool.eraser,
                    icon: Icons.auto_fix_normal_rounded,
                    label: isZh ? '橡皮擦' : 'Eraser',
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StylusCanvasPainter extends CustomPainter {
  const _StylusCanvasPainter({
    required this.strokes,
    required this.activeStroke,
    required this.hoverPosition,
    required this.hoverColor,
  });

  final List<StylusStroke> strokes;
  final StylusStroke? activeStroke;
  final Offset? hoverPosition;
  final Color hoverColor;

  @override
  void paint(Canvas canvas, Size size) {
    for (final s in strokes) {
      _paintStroke(canvas, s);
    }
    if (activeStroke != null) {
      _paintStroke(canvas, activeStroke!);
    }
    if (hoverPosition != null) {
      final reticle = Paint()
        ..color = hoverColor.withValues(alpha: 0.7)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      canvas.drawCircle(hoverPosition!, 8.0, reticle);
    }
  }

  void _paintStroke(Canvas canvas, StylusStroke stroke) {
    if (stroke.samples.isEmpty) return;
    if (stroke.tool == StylusTool.boxCallout && stroke.samples.length >= 2) {
      final rect = Rect.fromPoints(stroke.samples.first.point, stroke.samples.last.point);
      final paint = Paint()
        ..color = stroke.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke.baseWidth;
      canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(6)), paint);
      return;
    }
    final paint = Paint()
      ..color = stroke.color
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    if (stroke.samples.length == 1) {
      final p = stroke.samples.first;
      canvas.drawCircle(p.point, stroke.baseWidth * p.pressure * 0.5, paint..style = PaintingStyle.fill);
      return;
    }
    for (var i = 1; i < stroke.samples.length; i++) {
      final a = stroke.samples[i - 1];
      final b = stroke.samples[i];
      final avgPressure = (a.pressure + b.pressure) * 0.5;
      paint.strokeWidth = stroke.tool == StylusTool.highlighter
          ? stroke.baseWidth
          : stroke.baseWidth * (0.45 + avgPressure * 1.15);
      canvas.drawLine(a.point, b.point, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _StylusCanvasPainter oldDelegate) => true;
}
