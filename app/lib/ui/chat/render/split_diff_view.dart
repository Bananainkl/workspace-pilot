import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/theme.dart';
import 'diff_view.dart';

/// A paired row in a side-by-side diff view.
@immutable
class SplitDiffRow {
  const SplitDiffRow({
    this.hunkIndex,
    this.isHunkHeader = false,
    this.hunkHeader,
    this.leftLineNumber,
    this.leftText,
    this.leftKind,
    this.rightLineNumber,
    this.rightText,
    this.rightKind,
  });

  final int? hunkIndex;
  final bool isHunkHeader;
  final String? hunkHeader;
  final int? leftLineNumber;
  final String? leftText;
  final DiffLineKind? leftKind;
  final int? rightLineNumber;
  final String? rightText;
  final DiffLineKind? rightKind;
}

/// A parsed hunk block with its paired rows for hunk-level accept/revert/comment.
@immutable
class SplitDiffHunk {
  const SplitDiffHunk({
    required this.index,
    required this.header,
    required this.rows,
    required this.addedCount,
    required this.removedCount,
  });

  final int index;
  final String header;
  final List<SplitDiffRow> rows;
  final int addedCount;
  final int removedCount;
}

final _hunkHeaderRe = RegExp(r'^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@');

/// Pairs unified [DiffLine]s into side-by-side [SplitDiffHunk]s with line numbers.
List<SplitDiffHunk> buildSplitDiffHunks(List<DiffLine> lines) {
  final hunks = <SplitDiffHunk>[];
  var currentHeader = '@@ -1 +1 @@';
  var leftNo = 1;
  var rightNo = 1;
  var currentRows = <SplitDiffRow>[];
  var added = 0;
  var removed = 0;

  void flushHunk() {
    if (currentRows.isEmpty && hunks.isNotEmpty) return;
    if (currentRows.isEmpty) return;
    hunks.add(
      SplitDiffHunk(
        index: hunks.length,
        header: currentHeader,
        rows: List.unmodifiable(currentRows),
        addedCount: added,
        removedCount: removed,
      ),
    );
    currentRows = <SplitDiffRow>[];
    added = 0;
    removed = 0;
  }

  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    if (line.kind == DiffLineKind.meta) {
      i++;
      continue;
    }
    if (line.kind == DiffLineKind.hunk) {
      flushHunk();
      currentHeader = line.text;
      final m = _hunkHeaderRe.firstMatch(line.text);
      if (m != null) {
        leftNo = int.tryParse(m.group(1) ?? '1') ?? 1;
        rightNo = int.tryParse(m.group(2) ?? '1') ?? 1;
      }
      i++;
      continue;
    }
    if (line.kind == DiffLineKind.context) {
      final content = line.text.startsWith(' ') ? line.text.substring(1) : line.text;
      currentRows.add(
        SplitDiffRow(
          hunkIndex: hunks.length,
          leftLineNumber: leftNo++,
          leftText: content,
          leftKind: DiffLineKind.context,
          rightLineNumber: rightNo++,
          rightText: content,
          rightKind: DiffLineKind.context,
        ),
      );
      i++;
      continue;
    }
    // Pair consecutive deletions with consecutive additions side-by-side.
    final dels = <String>[];
    final adds = <String>[];
    while (i < lines.length && lines[i].kind == DiffLineKind.del) {
      final raw = lines[i].text;
      dels.add(raw.startsWith('-') ? raw.substring(1) : raw);
      removed++;
      i++;
    }
    while (i < lines.length && lines[i].kind == DiffLineKind.add) {
      final raw = lines[i].text;
      adds.add(raw.startsWith('+') ? raw.substring(1) : raw);
      added++;
      i++;
    }
    final pairCount = math.max(dels.length, adds.length);
    for (var k = 0; k < pairCount; k++) {
      final hasDel = k < dels.length;
      final hasAdd = k < adds.length;
      currentRows.add(
        SplitDiffRow(
          hunkIndex: hunks.length,
          leftLineNumber: hasDel ? leftNo++ : null,
          leftText: hasDel ? dels[k] : null,
          leftKind: hasDel ? DiffLineKind.del : null,
          rightLineNumber: hasAdd ? rightNo++ : null,
          rightText: hasAdd ? adds[k] : null,
          rightKind: hasAdd ? DiffLineKind.add : null,
        ),
      );
    }
  }
  flushHunk();
  return hunks;
}

/// Computes common prefix/suffix highlight range between two modified lines.
({int start, int endOld, int endNew}) computeIntraLineDiffRange(String oldLine, String newLine) {
  var start = 0;
  final minLen = math.min(oldLine.length, newLine.length);
  while (start < minLen && oldLine.codeUnitAt(start) == newLine.codeUnitAt(start)) {
    start++;
  }
  var endOld = oldLine.length;
  var endNew = newLine.length;
  while (endOld > start && endNew > start && oldLine.codeUnitAt(endOld - 1) == newLine.codeUnitAt(endNew - 1)) {
    endOld--;
    endNew--;
  }
  return (start: start, endOld: endOld, endNew: endNew);
}

/// Tablet-first Side-by-Side Diff viewer (Xiaomi Pad 8 Pro 3:2 & iPadOS) that
/// falls back automatically to unified [DiffView] when available width < [splitBreakpoint].
///
/// Supports:
/// - Paired old/new columns with intra-line character delta highlighting
/// - Hunk-level Accept / Revert / Comment-to-Agent actions
/// - Trackpad pinch/zoom font size controls & right-click copy
class SplitDiffView extends StatefulWidget {
  const SplitDiffView({
    super.key,
    required this.diffText,
    this.title,
    this.splitBreakpoint = 640.0,
    this.acceptedHunks = const {},
    this.revertedHunks = const {},
    this.onAcceptHunk,
    this.onRevertHunk,
    this.onCommentHunk,
  });

  final String diffText;
  final String? title;
  final double splitBreakpoint;
  final Set<int> acceptedHunks;
  final Set<int> revertedHunks;
  final void Function(SplitDiffHunk hunk)? onAcceptHunk;
  final void Function(SplitDiffHunk hunk)? onRevertHunk;
  final void Function(SplitDiffHunk hunk)? onCommentHunk;

  @override
  State<SplitDiffView> createState() => _SplitDiffViewState();
}

class _SplitDiffViewState extends State<SplitDiffView> {
  double _fontSize = 12.0;
  bool _forceUnified = false;

  void _adjustFont(double delta) {
    setState(() => _fontSize = (_fontSize + delta).clamp(10.0, 18.0));
  }

  @override
  Widget build(BuildContext context) {
    final parsed = parseUnifiedDiff(widget.diffText);
    final stats = diffStats(parsed);
    final hunks = buildSplitDiffHunks(parsed);
    final dsh = WorkspacePilotColors.of(context);
    final tokens = WorkbenchTokens.of(context);
    final scheme = Theme.of(context).colorScheme;

    return LayoutBuilder(
      builder: (context, constraints) {
        final useSplit = !_forceUnified && constraints.maxWidth >= widget.splitBreakpoint;
        return DecoratedBox(
          decoration: ShapeDecoration(
            color: dsh.codeWellBg,
            shape: RoundedSuperellipseBorder(
              borderRadius: AppShape.radiusMd,
              side: BorderSide(
                color: tokens.highContrast ? tokens.borderStrong : dsh.codeWellBorder,
                width: tokens.highContrast ? 1.5 : 0.5,
              ),
            ),
          ),
          child: ClipRRect(
            borderRadius: AppShape.radiusMd,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _DiffToolbar(
                  title: widget.title ?? 'Diff',
                  added: stats.added,
                  removed: stats.removed,
                  splitAvailable: constraints.maxWidth >= widget.splitBreakpoint,
                  isSplit: useSplit,
                  fontSize: _fontSize,
                  onToggleMode: () => setState(() => _forceUnified = !_forceUnified),
                  onZoomIn: () => _adjustFont(1.0),
                  onZoomOut: () => _adjustFont(-1.0),
                  onCopyAll: () => Clipboard.setData(ClipboardData(text: widget.diffText)),
                ),
                Expanded(
                  child: useSplit
                      ? ListView.builder(
                          key: const ValueKey('split-diff-list'),
                          padding: const EdgeInsets.only(bottom: 16),
                          itemCount: hunks.length,
                          itemBuilder: (context, index) {
                            final hunk = hunks[index];
                            return _SplitHunkBlock(
                              hunk: hunk,
                              fontSize: _fontSize,
                              accepted: widget.acceptedHunks.contains(hunk.index),
                              reverted: widget.revertedHunks.contains(hunk.index),
                              onAccept: widget.onAcceptHunk == null ? null : () => widget.onAcceptHunk!(hunk),
                              onRevert: widget.onRevertHunk == null ? null : () => widget.onRevertHunk!(hunk),
                              onComment: widget.onCommentHunk == null ? null : () => widget.onCommentHunk!(hunk),
                            );
                          },
                        )
                      : SingleChildScrollView(
                          key: const ValueKey('unified-diff-fallback'),
                          padding: const EdgeInsets.only(bottom: 16),
                          child: DiffView(lines: parsed, embedded: true),
                        ),
                ),
                if (hunks.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'No diff hunks detected',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _DiffToolbar extends StatelessWidget {
  const _DiffToolbar({
    required this.title,
    required this.added,
    required this.removed,
    required this.splitAvailable,
    required this.isSplit,
    required this.fontSize,
    required this.onToggleMode,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onCopyAll,
  });

  final String title;
  final int added;
  final int removed;
  final bool splitAvailable;
  final bool isSplit;
  final double fontSize;
  final VoidCallback onToggleMode;
  final VoidCallback onZoomIn;
  final VoidCallback onZoomOut;
  final VoidCallback onCopyAll;

  @override
  Widget build(BuildContext context) {
    final dsh = WorkspacePilotColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: dsh.codeWellHeader,
        border: Border(bottom: BorderSide(color: dsh.codeWellBorder, width: 0.5)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppType.mono(size: 12, weight: FontWeight.w600).copyWith(color: dsh.codeWellFg),
            ),
          ),
          Text('+$added', style: AppType.mono(size: 11, weight: FontWeight.w600).copyWith(color: dsh.diffAddFg)),
          const SizedBox(width: 6),
          Text('-$removed', style: AppType.mono(size: 11, weight: FontWeight.w600).copyWith(color: dsh.diffDelFg)),
          const SizedBox(width: 10),
          if (splitAvailable)
            _MiniToolbarButton(
              tooltip: isSplit ? 'Switch to Unified' : 'Switch to Side-by-Side',
              label: isSplit ? 'Split' : 'Unified',
              onTap: onToggleMode,
            ),
          IconButton(
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            tooltip: 'Decrease font size',
            onPressed: onZoomOut,
            icon: Icon(Icons.remove, color: scheme.onSurfaceVariant),
          ),
          Text('${fontSize.round()}', style: AppType.mono(size: 11).copyWith(color: dsh.lineNumberFg)),
          IconButton(
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            tooltip: 'Increase font size',
            onPressed: onZoomIn,
            icon: Icon(Icons.add, color: scheme.onSurfaceVariant),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            tooltip: 'Copy diff',
            onPressed: onCopyAll,
            icon: Icon(Icons.copy_rounded, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _MiniToolbarButton extends StatelessWidget {
  const _MiniToolbarButton({required this.tooltip, required this.label, required this.onTap});

  final String tooltip;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: scheme.outlineVariant, width: 0.75),
          ),
          child: Text(label, style: AppType.mono(size: 11, weight: FontWeight.w500).copyWith(color: scheme.onSurface)),
        ),
      ),
    );
  }
}

class _SplitHunkBlock extends StatelessWidget {
  const _SplitHunkBlock({
    required this.hunk,
    required this.fontSize,
    required this.accepted,
    required this.reverted,
    this.onAccept,
    this.onRevert,
    this.onComment,
  });

  final SplitDiffHunk hunk;
  final double fontSize;
  final bool accepted;
  final bool reverted;
  final VoidCallback? onAccept;
  final VoidCallback? onRevert;
  final VoidCallback? onComment;

  @override
  Widget build(BuildContext context) {
    final dsh = WorkspacePilotColors.of(context);
    final tokens = WorkbenchTokens.of(context);
    final mono = AppType.mono(size: fontSize, height: 1.5);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          color: dsh.codeWellHeader,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  hunk.header,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppType.mono(size: 11).copyWith(color: dsh.diffHunkFg),
                ),
              ),
              if (accepted)
                _HunkStatusChip(label: 'Accepted', color: dsh.successContainer, fg: dsh.onSuccessContainer)
              else if (reverted)
                _HunkStatusChip(label: 'Reverted', color: dsh.dangerContainer, fg: dsh.onDangerContainer),
              if (onAccept != null) ...[
                const SizedBox(width: 6),
                _MiniToolbarButton(tooltip: 'Accept hunk', label: 'Accept', onTap: onAccept!),
              ],
              if (onRevert != null) ...[
                const SizedBox(width: 6),
                _MiniToolbarButton(tooltip: 'Revert hunk', label: 'Revert', onTap: onRevert!),
              ],
              if (onComment != null) ...[
                const SizedBox(width: 6),
                _MiniToolbarButton(tooltip: 'Comment hunk to agent', label: 'Comment', onTap: onComment!),
              ],
            ],
          ),
        ),
        for (final row in hunk.rows) _buildPairRow(context, row, mono, dsh, tokens),
      ],
    );
  }

  Widget _buildPairRow(
    BuildContext context,
    SplitDiffRow row,
    TextStyle mono,
    WorkspacePilotColors dsh,
    WorkbenchTokens tokens,
  ) {
    final pairedChange =
        row.leftKind == DiffLineKind.del &&
        row.rightKind == DiffLineKind.add &&
        row.leftText != null &&
        row.rightText != null;
    final intra = pairedChange ? computeIntraLineDiffRange(row.leftText!, row.rightText!) : null;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _DiffSideCell(
              lineNumber: row.leftLineNumber,
              text: row.leftText,
              kind: row.leftKind,
              mono: mono,
              dsh: dsh,
              tokens: tokens,
              intraStart: intra?.start,
              intraEnd: intra?.endOld,
              intraBg: tokens.diffIntraDelBg,
            ),
          ),
          Container(width: 1, color: tokens.diffSideGutter),
          Expanded(
            child: _DiffSideCell(
              lineNumber: row.rightLineNumber,
              text: row.rightText,
              kind: row.rightKind,
              mono: mono,
              dsh: dsh,
              tokens: tokens,
              intraStart: intra?.start,
              intraEnd: intra?.endNew,
              intraBg: tokens.diffIntraAddBg,
            ),
          ),
        ],
      ),
    );
  }
}

class _DiffSideCell extends StatelessWidget {
  const _DiffSideCell({
    required this.lineNumber,
    required this.text,
    required this.kind,
    required this.mono,
    required this.dsh,
    required this.tokens,
    this.intraStart,
    this.intraEnd,
    this.intraBg,
  });

  final int? lineNumber;
  final String? text;
  final DiffLineKind? kind;
  final TextStyle mono;
  final WorkspacePilotColors dsh;
  final WorkbenchTokens tokens;
  final int? intraStart;
  final int? intraEnd;
  final Color? intraBg;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (kind) {
      DiffLineKind.add => (dsh.diffAddBg, dsh.diffAddFg),
      DiffLineKind.del => (dsh.diffDelBg, dsh.diffDelFg),
      DiffLineKind.context => (null, dsh.codeWellFg),
      _ => (tokens.diffSideGutter.withValues(alpha: 0.35), dsh.lineNumberFg),
    };
    final content = text ?? '';
    final baseStyle = mono.copyWith(color: fg);
    Widget lineWidget;
    if (intraStart != null &&
        intraEnd != null &&
        intraBg != null &&
        intraEnd! > intraStart! &&
        intraStart! >= 0 &&
        intraEnd! <= content.length) {
      lineWidget = Text.rich(
        TextSpan(
          style: baseStyle,
          children: [
            if (intraStart! > 0) TextSpan(text: content.substring(0, intraStart!)),
            TextSpan(
              text: content.substring(intraStart!, intraEnd!),
              style: baseStyle.copyWith(backgroundColor: intraBg),
            ),
            if (intraEnd! < content.length) TextSpan(text: content.substring(intraEnd!)),
          ],
        ),
        softWrap: true,
      );
    } else {
      lineWidget = Text(content.isEmpty ? ' ' : content, style: baseStyle, softWrap: true);
    }

    return Container(
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 34,
            child: Text(
              lineNumber?.toString() ?? '',
              textAlign: TextAlign.right,
              style: mono.copyWith(fontSize: math.max(10, (mono.fontSize ?? 12) - 1), color: dsh.lineNumberFg),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: lineWidget),
        ],
      ),
    );
  }
}

class _HunkStatusChip extends StatelessWidget {
  const _HunkStatusChip({required this.label, required this.color, required this.fg});

  final String label;
  final Color color;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(999)),
      child: Text(label, style: AppType.mono(size: 10, weight: FontWeight.w600).copyWith(color: fg)),
    );
  }
}
