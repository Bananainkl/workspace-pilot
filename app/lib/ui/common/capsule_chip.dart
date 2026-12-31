// The quiet filter capsule used where a filter has too
// many options for a SegmentedPill (plugin categories, phone brands).

import 'package:flutter/material.dart';

import '../theme/theme.dart';
import 'pressable.dart';

/// Material 3 Expressive 筛选胶囊：常规态为胶囊，选中或按压形变为柔和超椭圆
/// （`expressiveFastSpatial` 800 / 0.6），并具备色阶容器对比。
class CapsuleChoiceChip extends StatefulWidget {
  const CapsuleChoiceChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
    this.icon,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelected;

  /// A small mark before the label, for a capsule of another kind in the row.
  final IconData? icon;

  @override
  State<CapsuleChoiceChip> createState() => _CapsuleChoiceChipState();
}

class _CapsuleChoiceChipState extends State<CapsuleChoiceChip> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final shape = _pressed
        ? Squircle.border(AppShape.xs)
        : widget.selected
        ? Squircle.border(AppShape.sm)
        : const StadiumBorder();
    return Listener(
      onPointerDown: (_) => setState(() => _pressed = true),
      onPointerUp: (_) => setState(() => _pressed = false),
      onPointerCancel: (_) => setState(() => _pressed = false),
      child: Pressable(
        behavior: HitTestBehavior.translucent,
        child: Theme(
          // The chip's Material paints canvasColor under the fill; in dark mode
          // that opaque canvas hides the card the 7% white should sit on.
          data: dark ? theme.copyWith(canvasColor: Colors.transparent) : theme,
          child: ChoiceChip(
            label: Text(widget.label),
            avatar: widget.icon == null
                ? null
                : Icon(widget.icon, size: 14, color: widget.selected ? scheme.onPrimaryContainer : scheme.primary),
            selected: widget.selected,
            showCheckmark: false,
            onSelected: (_) => widget.onSelected(),
            shape: shape,
            side: widget.selected
                ? BorderSide(color: scheme.primary.withValues(alpha: dark ? 0.35 : 0.2), width: 0.75)
                : BorderSide.none,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            backgroundColor: dark ? Colors.white.withValues(alpha: 0.08) : scheme.surfaceContainerHighest.withValues(alpha: 0.75),
            selectedColor: scheme.primaryContainer,
            labelStyle: (widget.selected
                    ? M3ExpressiveTypography.of(context).labelLargeEmphasized
                    : theme.textTheme.labelLarge)
                ?.copyWith(
                  fontSize: 13,
                  color: widget.selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
                ),
          ),
        ),
      ),
    );
  }
}
