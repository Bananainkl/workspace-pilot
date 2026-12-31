import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Top-level panels hosted inside the tablet right-side Workbench Dock.
enum WorkbenchMode {
  /// Standard session inspector (`SessionDetailPage.panel` with all 8 tabs).
  details,

  /// Local Codex-style project workspace (`inputs/`, `outputs/`, `.workspace-pilot/PROJECT_MEMORY.md`).
  project,

  /// Side-by-side Diff reviewer with hunk actions.
  diff,

  /// Embedded side-by-side terminal pane.
  terminal,

  /// Live 3:2 Android background virtual display preview + takeover.
  virtualDisplay,

  /// Multi-engine Ops cockpit (Hermes Memory / Skills / Cron / Checkpoints / Logs).
  ops,
}

@immutable
class WorkbenchState {
  const WorkbenchState({
    this.mode = WorkbenchMode.ops,
    this.activeDiffTitle,
    this.activeDiffText,
    this.acceptedHunks = const {},
    this.revertedHunks = const {},
  });

  final WorkbenchMode mode;
  final String? activeDiffTitle;
  final String? activeDiffText;
  final Set<int> acceptedHunks;
  final Set<int> revertedHunks;

  WorkbenchState copyWith({
    WorkbenchMode? mode,
    String? activeDiffTitle,
    String? activeDiffText,
    bool clearDiff = false,
    Set<int>? acceptedHunks,
    Set<int>? revertedHunks,
  }) => WorkbenchState(
    mode: mode ?? this.mode,
    activeDiffTitle: clearDiff ? null : (activeDiffTitle ?? this.activeDiffTitle),
    activeDiffText: clearDiff ? null : (activeDiffText ?? this.activeDiffText),
    acceptedHunks: acceptedHunks ?? this.acceptedHunks,
    revertedHunks: revertedHunks ?? this.revertedHunks,
  );
}

class WorkbenchController extends Notifier<WorkbenchState> {
  @override
  WorkbenchState build() => const WorkbenchState();

  void selectMode(WorkbenchMode mode) {
    if (state.mode == mode) return;
    state = state.copyWith(mode: mode);
  }

  void openDiff({required String title, required String diffText}) {
    state = state.copyWith(
      mode: WorkbenchMode.diff,
      activeDiffTitle: title,
      activeDiffText: diffText,
      acceptedHunks: const {},
      revertedHunks: const {},
    );
  }

  void markHunkAccepted(int hunkIndex) {
    final nextAccepted = {...state.acceptedHunks, hunkIndex};
    final nextReverted = {...state.revertedHunks}..remove(hunkIndex);
    state = state.copyWith(acceptedHunks: nextAccepted, revertedHunks: nextReverted);
  }

  void markHunkReverted(int hunkIndex) {
    final nextReverted = {...state.revertedHunks, hunkIndex};
    final nextAccepted = {...state.acceptedHunks}..remove(hunkIndex);
    state = state.copyWith(acceptedHunks: nextAccepted, revertedHunks: nextReverted);
  }
}

final workbenchProvider = NotifierProvider<WorkbenchController, WorkbenchState>(WorkbenchController.new);
