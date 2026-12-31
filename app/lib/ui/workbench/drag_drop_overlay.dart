import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../tablet/tablet_capabilities.dart';
import '../theme/theme.dart';

/// Listens to Android HyperOS 3 / HyperConnect cross-window drag events (`dsh/drag_drop/events`)
/// and displays an Apple HIG frosted drop target overlay while items hover over Workspace Pilot.
class CrossWindowDragDropOverlay extends ConsumerStatefulWidget {
  const CrossWindowDragDropOverlay({
    super.key,
    required this.onDrop,
    required this.child,
  });

  final ValueChanged<CrossWindowDragEvent> onDrop;
  final Widget child;

  @override
  ConsumerState<CrossWindowDragDropOverlay> createState() => _CrossWindowDragDropOverlayState();
}

class _CrossWindowDragDropOverlayState extends ConsumerState<CrossWindowDragDropOverlay> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<CrossWindowDragEvent>>(crossWindowDragProvider, (_, next) {
      final event = next.value;
      if (event == null) return;
      switch (event.kind) {
        case DragDropEventKind.started || DragDropEventKind.entered || DragDropEventKind.location:
          if (!_hovering) setState(() => _hovering = true);
        case DragDropEventKind.exited || DragDropEventKind.ended:
          if (_hovering) setState(() => _hovering = false);
        case DragDropEventKind.drop:
          if (_hovering) setState(() => _hovering = false);
          widget.onDrop(event);
      }
    });

    final tokens = WorkbenchTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (_hovering)
          Positioned.fill(
            child: IgnorePointer(
              child: Container(
                margin: const EdgeInsets.all(14),
                decoration: ShapeDecoration(
                  color: tokens.dropZoneScrim,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: AppShape.radiusLg,
                    side: BorderSide(color: tokens.dropZoneBorder, width: 2.0),
                  ),
                ),
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                    decoration: ShapeDecoration(
                      color: tokens.surfaceElevated,
                      shape: RoundedSuperellipseBorder(
                        borderRadius: AppShape.radiusMd,
                        side: BorderSide(color: tokens.dropZoneBorder, width: 1.0),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.file_download_outlined, color: tokens.dropZoneBorder),
                        const SizedBox(width: 10),
                        Text(
                          context.l10n.viewDropFilesHint,
                          style: Theme.of(context).textTheme.titleSmall?.copyWith(color: scheme.onSurface),
                        ),
                      ],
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
