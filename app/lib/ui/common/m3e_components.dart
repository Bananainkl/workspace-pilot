import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/theme.dart';

/// Official Material 3 Expressive 7-shape morphing loading indicator.
///
/// Continuously morphs and rotates across the official 7-shape sequence
/// (`SoftBurst → Cookie9Sided → Pentagon → Pill → Cookie7Sided → Cookie4Sided → Oval`)
/// on [AppMotion.expressiveDefaultSpatialCurve] (`stiffness: 380, ratio: 0.8`)
/// spring beats.
///
/// When [contained] is true, draws the morphing polygon inside a circular
/// tonal `primaryContainer` badge (matching Google's `ContainedLoadingIndicator`).
/// Respects [AppMotion.reduced] by resting on the static `SoftBurst` mark.
class M3ExpressiveLoadingIndicator extends StatefulWidget {
  const M3ExpressiveLoadingIndicator({
    super.key,
    this.size = 38.0,
    this.contained = true,
    this.color,
    this.containerColor,
    this.semanticLabel,
    this.speedMultiplier = 1.0,
  });

  final double size;
  final bool contained;
  final Color? color;
  final Color? containerColor;
  final String? semanticLabel;

  /// Optional tempo multiplier (`0.4..2.5`), e.g. scaling morph tempo with token speed.
  final double speedMultiplier;

  @override
  State<M3ExpressiveLoadingIndicator> createState() => _M3ExpressiveLoadingIndicatorState();
}

class _M3ExpressiveLoadingIndicatorState extends State<M3ExpressiveLoadingIndicator>
    with SingleTickerProviderStateMixin {
  static const _baseBeatMs = 650;

  Duration get _beatDuration => Duration(
    milliseconds: (_baseBeatMs / widget.speedMultiplier.clamp(0.4, 2.5)).round(),
  );

  late final AnimationController _beat = AnimationController(vsync: this, duration: _beatDuration);
  int _shapeIndex = 0;
  bool _running = false;

  @override
  void didUpdateWidget(M3ExpressiveLoadingIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.speedMultiplier != widget.speedMultiplier) {
      _beat.duration = _beatDuration;
    }
  }

  @override
  void initState() {
    super.initState();
    _beat.addStatusListener(_onBeatComplete);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = AppMotion.reduced(context);
    if (reduce && _running) {
      _running = false;
      _beat.stop();
      _beat.value = 0.0;
    } else if (!reduce && !_running) {
      _running = true;
      _beat.forward(from: 0.0);
    }
  }

  void _onBeatComplete(AnimationStatus status) {
    if (status != AnimationStatus.completed || !_running || !mounted) return;
    // Advance shape index without calling setState: _M3LiveMorphPainter repaints
    // directly off _beat at 120/144Hz with zero widget-tree rebuilds.
    _shapeIndex = (_shapeIndex + 1) % M3ExpressiveGeometry.loadingMorphSequence.length;
    _beat.forward(from: 0.0);
  }

  @override
  void dispose() {
    _beat.removeStatusListener(_onBeatComplete);
    _beat.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final activeColor = widget.color ?? (widget.contained ? scheme.onPrimaryContainer : scheme.primary);
    final bgColor = widget.containerColor ?? scheme.primaryContainer;
    final innerSize = widget.contained ? widget.size * 0.62 : widget.size;

    final polygon = CustomPaint(
      size: Size.square(innerSize),
      painter: _M3LiveMorphPainter(
        beat: _beat,
        shapeIndex: () => _shapeIndex,
        isRunning: () => _running,
        color: activeColor,
      ),
    );

    Widget indicator = SizedBox.square(
      dimension: widget.size,
      child: Center(child: polygon),
    );

    if (widget.contained) {
      indicator = DecoratedBox(
        decoration: BoxDecoration(
          color: bgColor,
          shape: BoxShape.circle,
        ),
        child: indicator,
      );
    }

    return Semantics(
      label: widget.semanticLabel,
      child: RepaintBoundary(child: indicator),
    );
  }
}

class _M3LiveMorphPainter extends CustomPainter {
  _M3LiveMorphPainter({
    required this.beat,
    required this.shapeIndex,
    required this.isRunning,
    required this.color,
  }) : _paint = Paint()
         ..color = color
         ..style = PaintingStyle.fill
         ..isAntiAlias = true,
       super(repaint: beat);

  final Animation<double> beat;
  final int Function() shapeIndex;
  final bool Function() isRunning;
  final Color color;
  final Paint _paint;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final sequence = M3ExpressiveGeometry.loadingMorphSequence;
    final idx = shapeIndex();
    final from = sequence[idx];
    final to = sequence[(idx + 1) % sequence.length];
    final running = isRunning();
    final rawT = running ? beat.value : 0.0;
    final morphT = running ? AppMotion.expressiveSpatialCurve.transform(rawT) : 0.0;
    final baseAngle = idx * (math.pi / 2);
    final angle = baseAngle + (math.pi / 2) * (0.45 * rawT + 0.55 * morphT);
    final path = M3ExpressiveGeometry.buildMorphedPath(
      from,
      to,
      morphT,
      Offset.zero & size,
      rotationRadians: angle,
    );
    canvas.drawPath(path, _paint);
  }

  @override
  bool shouldRepaint(_M3LiveMorphPainter old) => old.color != color || old.beat != beat;
}

/// One segment inside an [M3ExpressiveButtonGroup].
@immutable
class M3ExpressiveGroupItem<T> {
  const M3ExpressiveGroupItem({
    required this.value,
    required this.label,
    this.icon,
    this.key,
    this.tooltip,
    this.selectedOverride,
  });

  final T value;
  final String label;
  final IconData? icon;
  final Key? key;
  final String? tooltip;

  /// Optional explicit active flag for multi-action / toggle strips where items
  /// represent independent actions rather than mutually exclusive radio choices.
  final bool? selectedOverride;
}

/// Official Material 3 Expressive Connected Button Group.
///
/// Key Material 3 Expressive behaviors implemented strictly to spec:
/// - Outer start and end corners are full-pill (`999dp`); adjacent inner corners
///   are tight (`8dp`), separated by a `2dp` gap.
/// - Selected segments morph to full-pill (`999dp`) with tonal `primaryContainer`
///   fill and emphasized typography.
/// - Pressing a segment expands its width by `+12%` while compressing adjacent
///   neighbor(s) via [AppMotion.expressiveFastSpatialCurve] (`stiffness: 800,
///   ratio: 0.6`), giving tangible physical spring push across the group.
class M3ExpressiveButtonGroup<T> extends StatefulWidget {
  const M3ExpressiveButtonGroup({
    super.key,
    required this.items,
    this.selected,
    required this.onSelected,
    this.expand = true,
    this.compact = false,
    this.height = 40.0,
  }) : assert(items.length >= 2);

  final List<M3ExpressiveGroupItem<T>> items;
  final T? selected;
  final ValueChanged<T> onSelected;

  /// When true, items fill the parent's width and perform live neighbor flex
  /// compression on press. When false, items size tightly to their content with
  /// subtle spring horizontal expansion on press.
  final bool expand;

  /// Compact density (smaller font & padding, e.g., right Workbench Dock bar).
  final bool compact;

  final double height;

  /// Width boost factor applied to the pressed segment (+12% per M3E spec).
  static const double pressExpansion = 0.12;

  @override
  State<M3ExpressiveButtonGroup<T>> createState() => _M3ExpressiveButtonGroupState<T>();
}

class _M3ExpressiveButtonGroupState<T> extends State<M3ExpressiveButtonGroup<T>> {
  int? _pressedIndex;

  /// Computes normalized flex weights for each item so pressing item `p`
  /// expands `p` by `+12%` and proportionally compresses its direct neighbor(s).
  List<double> _weights(int count) {
    final weights = List<double>.filled(count, 1.0);
    final p = _pressedIndex;
    if (p == null || p < 0 || p >= count) return weights;
    const boost = M3ExpressiveButtonGroup.pressExpansion;
    weights[p] = 1.0 + boost;
    final hasLeft = p > 0;
    final hasRight = p < count - 1;
    if (hasLeft && hasRight) {
      weights[p - 1] = 1.0 - boost / 2;
      weights[p + 1] = 1.0 - boost / 2;
    } else if (hasLeft) {
      weights[p - 1] = 1.0 - boost;
    } else if (hasRight) {
      weights[p + 1] = 1.0 - boost;
    }
    return weights;
  }

  BorderRadius _radiusFor({
    required int index,
    required int count,
    required bool selected,
    required bool pressed,
  }) {
    const outer = Radius.circular(999);
    if (selected && !pressed) {
      return const BorderRadius.all(outer);
    }
    final inner = Radius.circular(pressed ? 6.0 : (widget.compact ? 8.0 : 10.0));
    final isFirst = index == 0;
    final isLast = index == count - 1;
    return BorderRadius.only(
      topLeft: isFirst ? outer : inner,
      bottomLeft: isFirst ? outer : inner,
      topRight: isLast ? outer : inner,
      bottomRight: isLast ? outer : inner,
    );
  }

  Widget _buildSegment(
    BuildContext context, {
    required int index,
    required int count,
    required M3ExpressiveGroupItem<T> item,
    double? targetWidth,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
    final reduced = AppMotion.reduced(context);
    final selected = item.selectedOverride ?? (widget.selected != null && item.value == widget.selected);
    final pressed = _pressedIndex == index;

    final bg = selected
        ? scheme.primaryContainer
        : dark
        ? scheme.surfaceContainerHigh
        : scheme.surfaceContainerHighest.withValues(alpha: 0.78);
    final fg = selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant;
    final borderRadius = _radiusFor(index: index, count: count, selected: selected, pressed: pressed);

    final spatialDuration = reduced ? Duration.zero : AppMotion.expressiveFastSpatialCurve.duration;
    final spatialCurve = reduced ? Curves.linear : AppMotion.expressiveFastSpatialCurve;

    final useCompactDensity = widget.expand && count >= 4;
    final hPad = widget.compact
        ? (pressed ? 7.5 : 6.0)
        : widget.expand && count >= 5
        ? (pressed ? 6.0 : 4.0)
        : widget.expand && count == 4
        ? (pressed ? 9.0 : 7.0)
        : (pressed ? 15.0 : 12.0);
    final iconSize = widget.compact ? 13.0 : 16.0;
    final fontSize = widget.compact
        ? 11.5
        : widget.expand && count >= 5
        ? 12.0
        : widget.expand && count == 4
        ? 12.5
        : 13.0;

    final labelText = Text(
      item.label,
      maxLines: 1,
      softWrap: false,
      overflow: useCompactDensity ? TextOverflow.visible : TextOverflow.ellipsis,
      style: (selected ? M3ExpressiveTypography.of(context).labelMediumEmphasized : theme.textTheme.labelMedium)
          ?.copyWith(
            fontSize: fontSize,
            color: selected ? scheme.onPrimaryContainer : scheme.onSurface,
          ),
    );

    Widget content = AnimatedContainer(
      duration: spatialDuration,
      curve: spatialCurve,
      width: targetWidth,
      height: widget.height,
      padding: EdgeInsets.symmetric(horizontal: hPad),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: borderRadius,
        border: highContrast
            ? Border.all(
                color: selected ? scheme.primary : scheme.outline,
                width: selected ? 1.5 : 1.0,
              )
            : selected
            ? Border.all(color: scheme.primary.withValues(alpha: dark ? 0.42 : 0.25), width: 1.0)
            : null,
      ),
      child: Row(
        mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (item.icon != null) ...[
            Icon(item.icon, size: iconSize, color: selected ? scheme.primary : fg),
            SizedBox(width: widget.compact ? 3 : 6),
          ],
          Flexible(
            child: useCompactDensity
                ? FittedBox(fit: BoxFit.scaleDown, child: labelText)
                : labelText,
          ),
        ],
      ),
    );

    content = Semantics(
      button: true,
      selected: selected,
      label: item.tooltip ?? item.label,
      excludeSemantics: true,
      onTap: () => widget.onSelected(item.value),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) => setState(() => _pressedIndex = index),
          onPointerUp: (_) => setState(() => _pressedIndex = null),
          onPointerCancel: (_) => setState(() => _pressedIndex = null),
          child: GestureDetector(
            key: item.key,
            behavior: HitTestBehavior.opaque,
            onTap: () => widget.onSelected(item.value),
            child: content,
          ),
        ),
      ),
    );

    if (item.tooltip != null) {
      content = Tooltip(message: item.tooltip!, child: content);
    }
    return content;
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.items.length;
    const gap = 2.0;
    if (!widget.expand) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < count; i++) ...[
            if (i > 0) const SizedBox(width: gap),
            _buildSegment(context, index: i, count: count, item: widget.items[i]),
          ],
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final totalGap = gap * (count - 1);
        final avail = math.max(0.0, constraints.maxWidth - totalGap);
        final weights = _weights(count);
        final sum = weights.fold<double>(0.0, (a, b) => a + b);
        return Row(
          mainAxisSize: MainAxisSize.max,
          children: [
            for (var i = 0; i < count; i++) ...[
              if (i > 0) const SizedBox(width: gap),
              _buildSegment(
                context,
                index: i,
                count: count,
                item: widget.items[i],
                targetWidth: sum > 0 ? avail * (weights[i] / sum) : avail / count,
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Official Material 3 Expressive Split Button.
///
/// Consists of a leading primary action pill separated by a `2dp` gap from a
/// trailing menu/expand pill whose chevron smoothly rotates `0° ↔ 180°` on
/// [AppMotion.expressiveFastSpatialCurve] (`800 / 0.6`) and morphs inner corner
/// radius when pressed or expanded.
class M3ExpressiveSplitButton extends StatefulWidget {
  const M3ExpressiveSplitButton({
    super.key,
    required this.label,
    required this.onPrimaryTap,
    required this.onMenuTap,
    this.leadingIcon,
    this.expanded = false,
    this.height = 44.0,
    this.tonal = true,
    this.menuTooltip,
  });

  final String label;
  final IconData? leadingIcon;
  final VoidCallback onPrimaryTap;
  final VoidCallback onMenuTap;
  final bool expanded;
  final double height;
  final bool tonal;
  final String? menuTooltip;

  @override
  State<M3ExpressiveSplitButton> createState() => _M3ExpressiveSplitButtonState();
}

class _M3ExpressiveSplitButtonState extends State<M3ExpressiveSplitButton> {
  bool _primaryPressed = false;
  bool _menuPressed = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final reduced = AppMotion.reduced(context);
    final duration = reduced ? Duration.zero : AppMotion.expressiveFastSpatialCurve.duration;
    final curve = reduced ? Curves.linear : AppMotion.expressiveFastSpatialCurve;

    final bg = widget.tonal ? scheme.primaryContainer : scheme.primary;
    final fg = widget.tonal ? scheme.onPrimaryContainer : scheme.onPrimary;
    const outer = Radius.circular(999);
    final leadingInner = Radius.circular(_primaryPressed ? 12.0 : 4.0);
    final trailingInner = Radius.circular((_menuPressed || widget.expanded) ? 999.0 : 4.0);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTapDown: (_) => setState(() => _primaryPressed = true),
            onTapUp: (_) => setState(() => _primaryPressed = false),
            onTapCancel: () => setState(() => _primaryPressed = false),
            onTap: widget.onPrimaryTap,
            child: AnimatedContainer(
              duration: duration,
              curve: curve,
              height: widget.height,
              padding: const EdgeInsets.only(left: 18, right: 14),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.only(
                  topLeft: outer,
                  bottomLeft: outer,
                  topRight: leadingInner,
                  bottomRight: leadingInner,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.leadingIcon != null) ...[
                    Icon(widget.leadingIcon, size: 18, color: fg),
                    const SizedBox(width: 8),
                  ],
                  Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: M3ExpressiveTypography.of(context).labelLargeEmphasized.copyWith(color: fg),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 2),
        Tooltip(
          message: widget.menuTooltip ?? widget.label,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTapDown: (_) => setState(() => _menuPressed = true),
              onTapUp: (_) => setState(() => _menuPressed = false),
              onTapCancel: () => setState(() => _menuPressed = false),
              onTap: widget.onMenuTap,
              child: AnimatedContainer(
                duration: duration,
                curve: curve,
                height: widget.height,
                width: widget.height,
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.only(
                    topLeft: trailingInner,
                    bottomLeft: trailingInner,
                    topRight: outer,
                    bottomRight: outer,
                  ),
                ),
                child: Center(
                  child: AnimatedRotation(
                    turns: widget.expanded ? 0.5 : 0.0,
                    duration: duration,
                    curve: curve,
                    child: Icon(Icons.keyboard_arrow_down_rounded, size: 20, color: fg),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Official Material 3 Expressive Floating Toolbar (horizontal or vertical).
///
/// Houses grouped icon buttons or connected action controls inside a floating
/// pill tonal container (`surfaceContainerHigh` + crisp hairline border + soft
/// ambient lift), adapting cleanly to Light, Dark, and High-Contrast tokens.
class M3ExpressiveFloatingToolbar extends StatelessWidget {
  const M3ExpressiveFloatingToolbar({
    super.key,
    required this.children,
    this.axis = Axis.horizontal,
    this.spacing = 4.0,
    this.padding,
    this.vibrant = false,
  });

  final List<Widget> children;
  final Axis axis;
  final double spacing;
  final EdgeInsetsGeometry? padding;

  /// Uses `primaryContainer` tonal vibrant styling instead of standard
  /// `surfaceContainerHigh`.
  final bool vibrant;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;

    final bg = vibrant
        ? scheme.primaryContainer
        : dark
        ? scheme.surfaceContainerHigh.withValues(alpha: 0.94)
        : scheme.surfaceContainerLowest.withValues(alpha: 0.96);
    final borderColor = highContrast
        ? scheme.outline
        : vibrant
        ? scheme.primary.withValues(alpha: 0.25)
        : scheme.outlineVariant.withValues(alpha: dark ? 0.55 : 0.72);

    final spaced = <Widget>[
      for (var i = 0; i < children.length; i++) ...[
        if (i > 0)
          axis == Axis.horizontal ? SizedBox(width: spacing) : SizedBox(height: spacing),
        children[i],
      ],
    ];

    final content = axis == Axis.horizontal
        ? Row(mainAxisSize: MainAxisSize.min, children: spaced)
        : Column(mainAxisSize: MainAxisSize.min, children: spaced);

    return DecoratedBox(
      decoration: ShapeDecoration(
        color: bg,
        shape: StadiumBorder(
          side: BorderSide(color: borderColor, width: highContrast ? 1.5 : 0.75),
        ),
        shadows: highContrast
            ? null
            : [
                BoxShadow(
                  color: scheme.shadow.withValues(alpha: dark ? 0.32 : 0.10),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
      ),
      child: Padding(
        padding: padding ??
            (axis == Axis.horizontal
                ? const EdgeInsets.symmetric(horizontal: 8, vertical: 6)
                : const EdgeInsets.symmetric(horizontal: 5, vertical: 6)),
        child: content,
      ),
    );
  }
}

/// Official Material 3 Expressive / Android 17 undulating linear wavy progress indicator.
///
/// Renders a smoothly propagating sinusoidal wave (`LinearWavyProgressIndicator`)
/// with a luminous highlight crest sweeping horizontally along the wave, used to
/// keep AI thinking, tool execution, and engine boot unmistakably alive on the
/// main screen. Collapses cleanly to a static flat bar under [AppMotion.reduced].
class M3ExpressiveWavyProgress extends StatefulWidget {
  const M3ExpressiveWavyProgress({
    super.key,
    this.width,
    this.height = 9.0,
    this.amplitude = 2.8,
    this.wavelength = 22.0,
    this.strokeWidth = 2.4,
    this.color,
    this.trackColor,
    this.active = true,
    this.semanticLabel,
  });

  final double? width;
  final double height;
  final double amplitude;
  final double wavelength;
  final double strokeWidth;
  final Color? color;
  final Color? trackColor;
  final bool active;
  final String? semanticLabel;

  @override
  State<M3ExpressiveWavyProgress> createState() => _M3ExpressiveWavyProgressState();
}

class _M3ExpressiveWavyProgressState extends State<M3ExpressiveWavyProgress>
    with TickerProviderStateMixin {
  late final AnimationController _phase = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );
  late final AnimationController _amp = AnimationController(
    vsync: this,
    duration: AppMotion.expressiveFastSpatialCurve.duration,
    value: widget.active ? 1.0 : 0.0,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(M3ExpressiveWavyProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _sync();
  }

  void _sync() {
    final reduced = AppMotion.reduced(context);
    if (reduced) {
      _phase.stop();
      _amp.value = 0.0;
      return;
    }
    if (widget.active) {
      if (!_phase.isAnimating) _phase.repeat();
      _amp.animateTo(1.0, curve: AppMotion.expressiveFastSpatialCurve);
    } else {
      _amp.animateTo(0.0, curve: AppMotion.expressiveFastEffectsCurve).whenCompleteOrCancel(() {
        if (mounted && !widget.active) _phase.stop();
      });
    }
  }

  @override
  void dispose() {
    _phase.dispose();
    _amp.dispose();
    super.dispose();
  }

  late final Listenable _repaint = Listenable.merge([_phase, _amp]);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final activeColor = widget.color ?? scheme.primary;
    final highlightColor = Color.lerp(activeColor, dark ? Colors.white : scheme.tertiary, dark ? 0.42 : 0.35)!;
    final track = widget.trackColor ?? activeColor.withValues(alpha: dark ? 0.16 : 0.12);
    return Semantics(
      label: widget.semanticLabel,
      child: RepaintBoundary(
        child: SizedBox(
          height: widget.height,
          width: widget.width ?? double.infinity,
          child: CustomPaint(
            painter: _M3WavyProgressPainter(
              repaint: _repaint,
              phaseAnimation: _phase,
              ampAnimation: _amp,
              maxAmplitude: widget.amplitude,
              wavelength: widget.wavelength,
              strokeWidth: widget.strokeWidth,
              color: activeColor,
              highlightColor: highlightColor,
              trackColor: track,
            ),
          ),
        ),
      ),
    );
  }
}

class _M3WavyProgressPainter extends CustomPainter {
  _M3WavyProgressPainter({
    required Listenable repaint,
    required this.phaseAnimation,
    required this.ampAnimation,
    required this.maxAmplitude,
    required this.wavelength,
    required this.strokeWidth,
    required this.color,
    required this.highlightColor,
    required this.trackColor,
  }) : _trackPaint = Paint()
         ..color = trackColor
         ..strokeWidth = strokeWidth * 0.65
         ..strokeCap = StrokeCap.round,
       _wavePaint = Paint()
         ..style = PaintingStyle.stroke
         ..strokeWidth = strokeWidth
         ..strokeCap = StrokeCap.round
         ..strokeJoin = StrokeJoin.round,
       super(repaint: repaint);

  final Animation<double> phaseAnimation;
  final Animation<double> ampAnimation;
  final double maxAmplitude;
  final double wavelength;
  final double strokeWidth;
  final Color color;
  final Color highlightColor;
  final Color trackColor;
  final Paint _trackPaint;
  final Paint _wavePaint;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final midY = size.height / 2;
    final maxAllowed = math.max(0.0, (size.height - strokeWidth) / 2);
    final amp = (maxAmplitude * ampAnimation.value.clamp(0.0, 1.3)).clamp(0.0, maxAllowed);
    final phase = phaseAnimation.value * 2 * math.pi;
    final sheen = phaseAnimation.value;

    // Subtle track line
    canvas.drawLine(
      Offset(strokeWidth / 2, midY),
      Offset(size.width - strokeWidth / 2, midY),
      _trackPaint,
    );

    // Continuous M3E sinusoidal wave with sweeping luminous sheen
    final path = Path();
    final step = math.max(1.8, wavelength / 12.0);
    final freq = (2 * math.pi) / math.max(8.0, wavelength);
    final startX = strokeWidth / 2;
    final endX = size.width - strokeWidth / 2;
    final span = math.max(1.0, endX - startX);
    var first = true;
    for (var x = startX; x <= endX; x += step) {
      final norm = ((x - startX) / span).clamp(0.0, 1.0);
      final envelope = math.sin(norm * math.pi).clamp(0.0, 1.0);
      final env = math.pow(envelope, 0.22).toDouble();
      final y = midY + math.sin(x * freq - phase) * amp * env;
      if (first) {
        path.moveTo(x, y);
        first = false;
      } else {
        path.lineTo(x, y);
      }
    }
    if (!first) {
      path.lineTo(endX, midY);
    }

    final center = (sheen * 1.6) - 0.3;
    _wavePaint.shader = LinearGradient(
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
      colors: [
        color.withValues(alpha: 0.45),
        color,
        highlightColor,
        color,
        color.withValues(alpha: 0.45),
      ],
      stops: [
        (center - 0.42).clamp(0.0, 1.0),
        (center - 0.16).clamp(0.0, 1.0),
        center.clamp(0.0, 1.0),
        (center + 0.16).clamp(0.0, 1.0),
        (center + 0.42).clamp(0.0, 1.0),
      ],
    ).createShader(Offset.zero & size);

    canvas.drawPath(path, _wavePaint);
  }

  @override
  bool shouldRepaint(_M3WavyProgressPainter old) =>
      old.maxAmplitude != maxAmplitude ||
      old.wavelength != wavelength ||
      old.strokeWidth != strokeWidth ||
      old.color != color ||
      old.highlightColor != highlightColor ||
      old.trackColor != trackColor;
}

/// Shows an Android 17 / Material 3 Expressive dialog with organic spring scale
/// (`0.90 -> 1.0`, [AppMotion.expressiveDefaultSpatialCurve]) and critically
/// damped Effects opacity fade (zero opacity overshoot).
Future<T?> showM3ExpressiveDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool useRootNavigator = true,
  Color? barrierColor,
  RouteSettings? routeSettings,
}) {
  final reduced = AppMotion.reduced(context);
  final theme = Theme.of(context);
  final scrim = barrierColor ?? theme.dialogTheme.barrierColor ?? Colors.black54;
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: scrim,
    useRootNavigator: useRootNavigator,
    routeSettings: routeSettings,
    transitionDuration: reduced ? Duration.zero : AppMotion.expressiveDefaultSpatialCurve.duration,
    pageBuilder: (dialogContext, _, _) => builder(dialogContext),
    transitionBuilder: (dialogContext, animation, _, child) {
      if (reduced) return child;
      final spatial = CurvedAnimation(
        parent: animation,
        curve: AppMotion.expressiveDefaultSpatialCurve,
        reverseCurve: AppMotion.expressiveFastEffectsCurve.flipped,
      );
      final effects = CurvedAnimation(
        parent: animation,
        curve: AppMotion.expressiveFastEffectsCurve,
        reverseCurve: AppMotion.expressiveFastEffectsCurve.flipped,
      );
      return FadeTransition(
        opacity: effects,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.90, end: 1.0).animate(spatial),
          child: child,
        ),
      );
    },
  );
}
