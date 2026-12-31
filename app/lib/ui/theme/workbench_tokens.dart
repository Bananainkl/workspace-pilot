import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

import 'accent.dart';
import 'palette.dart';

/// Apple HIG three-state (Light / Dark / High-Contrast) design tokens for the
/// Workspace Pilot v2.0 tablet & desktop workbench:
/// - Pointer hover / active surfaces & keyboard Tab focus rings
/// - Resizable splitter rails & cross-window drag-and-drop overlays
/// - Side-by-side diff intra-line highlight & gutter contrast
/// - Multi-engine semantic badges (DSH / Codex / Hermes)
/// - Focus Pen Pro / Apple Pencil annotation defaults
///
/// Calling [WorkbenchTokens.of] automatically promotes to the high-contrast
/// token set whenever `MediaQuery.highContrastOf(context)` is enabled.
@immutable
class WorkbenchTokens extends ThemeExtension<WorkbenchTokens> {
  const WorkbenchTokens({
    required this.highContrast,
    required this.hoverSurface,
    required this.activeSurface,
    required this.focusRing,
    required this.focusRingWidth,
    required this.splitterRest,
    required this.splitterHover,
    required this.splitterActive,
    required this.dropZoneScrim,
    required this.dropZoneBorder,
    required this.diffSideGutter,
    required this.diffIntraAddBg,
    required this.diffIntraDelBg,
    required this.engineWorkspacePilot,
    required this.engineCodex,
    required this.engineHermes,
    required this.engineBadgeFg,
    required this.stylusInkPrimary,
    required this.stylusInkHighlight,
    required this.surfaceElevated,
    required this.borderStrong,
  });

  final bool highContrast;
  final Color hoverSurface;
  final Color activeSurface;
  final Color focusRing;
  final double focusRingWidth;
  final Color splitterRest;
  final Color splitterHover;
  final Color splitterActive;
  final Color dropZoneScrim;
  final Color dropZoneBorder;
  final Color diffSideGutter;
  final Color diffIntraAddBg;
  final Color diffIntraDelBg;
  final Color engineWorkspacePilot;
  final Color engineCodex;
  final Color engineHermes;
  final Color engineBadgeFg;
  final Color stylusInkPrimary;
  final Color stylusInkHighlight;
  final Color surfaceElevated;
  final Color borderStrong;

  /// Resolves the active token set, honoring OS-level high-contrast accessibility.
  static WorkbenchTokens of(BuildContext context) {
    final theme = Theme.of(context);
    final ext = theme.extension<WorkbenchTokens>();
    final wantHighContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
    final dark = theme.brightness == Brightness.dark;
    if (wantHighContrast) {
      return dark ? WorkbenchTokens.highContrastDark() : WorkbenchTokens.highContrastLight();
    }
    if (ext != null) return ext;
    return dark ? WorkbenchTokens.dark() : WorkbenchTokens.light();
  }

  /// State 1: Light (Apple HIG frosted daylight clarity).
  factory WorkbenchTokens.light([AppAccent accent = AppAccent.mist]) {
    final n = NeutralTones.forAccent(accent);
    final ink = n.shadowInk;
    return WorkbenchTokens(
      highContrast: false,
      hoverSurface: ink.withValues(alpha: 0.05),
      activeSurface: ink.withValues(alpha: 0.10),
      focusRing: accent.seed,
      focusRingWidth: 2.0,
      splitterRest: ink.withValues(alpha: 0.09),
      splitterHover: accent.seed.withValues(alpha: 0.55),
      splitterActive: accent.seed,
      dropZoneScrim: accent.seed.withValues(alpha: 0.10),
      dropZoneBorder: accent.seed,
      diffSideGutter: const Color(0xFFE3E7F0),
      diffIntraAddBg: const Color(0xFFA7E3BD),
      diffIntraDelBg: const Color(0xFFFFBDB8),
      engineWorkspacePilot: const Color(0xFF2948FF),
      engineCodex: const Color(0xFF0D9488),
      engineHermes: const Color(0xFF7C3AED),
      engineBadgeFg: const Color(0xFFFFFFFF),
      stylusInkPrimary: const Color(0xFFE11D48),
      stylusInkHighlight: const Color(0x88FACC15),
      surfaceElevated: const Color(0xFFFFFFFF),
      borderStrong: ink.withValues(alpha: 0.14),
    );
  }

  /// State 2: Dark (deep slate workbench for long-session OLED / 3.2K matte glass).
  factory WorkbenchTokens.dark([AppAccent accent = AppAccent.mist]) {
    const white = Color(0xFFFFFFFF);
    return WorkbenchTokens(
      highContrast: false,
      hoverSurface: white.withValues(alpha: 0.07),
      activeSurface: white.withValues(alpha: 0.13),
      focusRing: accent.seedDark,
      focusRingWidth: 2.0,
      splitterRest: white.withValues(alpha: 0.10),
      splitterHover: accent.seedDark.withValues(alpha: 0.65),
      splitterActive: accent.seedDark,
      dropZoneScrim: accent.seedDark.withValues(alpha: 0.16),
      dropZoneBorder: accent.seedDark,
      diffSideGutter: const Color(0xFF1E222B),
      diffIntraAddBg: const Color(0xFF2B6B44),
      diffIntraDelBg: const Color(0xFF7D3431),
      engineWorkspacePilot: const Color(0xFF8FA8FF),
      engineCodex: const Color(0xFF5EEAD4),
      engineHermes: const Color(0xFFC4B5FD),
      engineBadgeFg: const Color(0xFF091445),
      stylusInkPrimary: const Color(0xFFFF5C7C),
      stylusInkHighlight: const Color(0x88FDE047),
      surfaceElevated: const Color(0xFF181F33),
      borderStrong: white.withValues(alpha: 0.18),
    );
  }

  /// State 3a: High-Contrast Light (WCAG AAA >= 7:1 text/border contrast, opaque surfaces).
  factory WorkbenchTokens.highContrastLight([AppAccent accent = AppAccent.mist]) => const WorkbenchTokens(
    highContrast: true,
    hoverSurface: Color(0x1F000000),
    activeSurface: Color(0x33000000),
    focusRing: Color(0xFF003B8E),
    focusRingWidth: 3.0,
    splitterRest: Color(0xFF333842),
    splitterHover: Color(0xFF003B8E),
    splitterActive: Color(0xFF002460),
    dropZoneScrim: Color(0x26003B8E),
    dropZoneBorder: Color(0xFF003B8E),
    diffSideGutter: Color(0xFFD5DAE5),
    diffIntraAddBg: Color(0xFF7BD39B),
    diffIntraDelBg: Color(0xFFFF9A93),
    engineWorkspacePilot: Color(0xFF003B8E),
    engineCodex: Color(0xFF004F32),
    engineHermes: Color(0xFF4F166E),
    engineBadgeFg: Color(0xFFFFFFFF),
    stylusInkPrimary: Color(0xFFB00020),
    stylusInkHighlight: Color(0xBBFFD600),
    surfaceElevated: Color(0xFFFFFFFF),
    borderStrong: Color(0xFF111418),
  );

  /// State 3b: High-Contrast Dark (WCAG AAA >= 7:1 contrast on pure dark slate).
  factory WorkbenchTokens.highContrastDark([AppAccent accent = AppAccent.mist]) => const WorkbenchTokens(
    highContrast: true,
    hoverSurface: Color(0x29FFFFFF),
    activeSurface: Color(0x40FFFFFF),
    focusRing: Color(0xFF9AC8FF),
    focusRingWidth: 3.0,
    splitterRest: Color(0xFF9BA3B4),
    splitterHover: Color(0xFF9AC8FF),
    splitterActive: Color(0xFFFFFFFF),
    dropZoneScrim: Color(0x339AC8FF),
    dropZoneBorder: Color(0xFF9AC8FF),
    diffSideGutter: Color(0xFF0B0E14),
    diffIntraAddBg: Color(0xFF2F8A52),
    diffIntraDelBg: Color(0xFFA8322D),
    engineWorkspacePilot: Color(0xFF9AC8FF),
    engineCodex: Color(0xFF7CF0BE),
    engineHermes: Color(0xFFE5B3FF),
    engineBadgeFg: Color(0xFF000000),
    stylusInkPrimary: Color(0xFFFF6E6E),
    stylusInkHighlight: Color(0xCCFFEE58),
    surfaceElevated: Color(0xFF0E1117),
    borderStrong: Color(0xFFE6ECF5),
  );

  @override
  WorkbenchTokens copyWith({
    bool? highContrast,
    Color? hoverSurface,
    Color? activeSurface,
    Color? focusRing,
    double? focusRingWidth,
    Color? splitterRest,
    Color? splitterHover,
    Color? splitterActive,
    Color? dropZoneScrim,
    Color? dropZoneBorder,
    Color? diffSideGutter,
    Color? diffIntraAddBg,
    Color? diffIntraDelBg,
    Color? engineWorkspacePilot,
    Color? engineCodex,
    Color? engineHermes,
    Color? engineBadgeFg,
    Color? stylusInkPrimary,
    Color? stylusInkHighlight,
    Color? surfaceElevated,
    Color? borderStrong,
  }) => WorkbenchTokens(
    highContrast: highContrast ?? this.highContrast,
    hoverSurface: hoverSurface ?? this.hoverSurface,
    activeSurface: activeSurface ?? this.activeSurface,
    focusRing: focusRing ?? this.focusRing,
    focusRingWidth: focusRingWidth ?? this.focusRingWidth,
    splitterRest: splitterRest ?? this.splitterRest,
    splitterHover: splitterHover ?? this.splitterHover,
    splitterActive: splitterActive ?? this.splitterActive,
    dropZoneScrim: dropZoneScrim ?? this.dropZoneScrim,
    dropZoneBorder: dropZoneBorder ?? this.dropZoneBorder,
    diffSideGutter: diffSideGutter ?? this.diffSideGutter,
    diffIntraAddBg: diffIntraAddBg ?? this.diffIntraAddBg,
    diffIntraDelBg: diffIntraDelBg ?? this.diffIntraDelBg,
    engineWorkspacePilot: engineWorkspacePilot ?? this.engineWorkspacePilot,
    engineCodex: engineCodex ?? this.engineCodex,
    engineHermes: engineHermes ?? this.engineHermes,
    engineBadgeFg: engineBadgeFg ?? this.engineBadgeFg,
    stylusInkPrimary: stylusInkPrimary ?? this.stylusInkPrimary,
    stylusInkHighlight: stylusInkHighlight ?? this.stylusInkHighlight,
    surfaceElevated: surfaceElevated ?? this.surfaceElevated,
    borderStrong: borderStrong ?? this.borderStrong,
  );

  @override
  WorkbenchTokens lerp(WorkbenchTokens? other, double t) {
    if (other is! WorkbenchTokens) return this;
    Color mix(Color a, Color b) => Color.lerp(a, b, t)!;
    return WorkbenchTokens(
      highContrast: t < 0.5 ? highContrast : other.highContrast,
      hoverSurface: mix(hoverSurface, other.hoverSurface),
      activeSurface: mix(activeSurface, other.activeSurface),
      focusRing: mix(focusRing, other.focusRing),
      focusRingWidth: lerpDouble(focusRingWidth, other.focusRingWidth, t)!,
      splitterRest: mix(splitterRest, other.splitterRest),
      splitterHover: mix(splitterHover, other.splitterHover),
      splitterActive: mix(splitterActive, other.splitterActive),
      dropZoneScrim: mix(dropZoneScrim, other.dropZoneScrim),
      dropZoneBorder: mix(dropZoneBorder, other.dropZoneBorder),
      diffSideGutter: mix(diffSideGutter, other.diffSideGutter),
      diffIntraAddBg: mix(diffIntraAddBg, other.diffIntraAddBg),
      diffIntraDelBg: mix(diffIntraDelBg, other.diffIntraDelBg),
      engineWorkspacePilot: mix(engineWorkspacePilot, other.engineWorkspacePilot),
      engineCodex: mix(engineCodex, other.engineCodex),
      engineHermes: mix(engineHermes, other.engineHermes),
      engineBadgeFg: mix(engineBadgeFg, other.engineBadgeFg),
      stylusInkPrimary: mix(stylusInkPrimary, other.stylusInkPrimary),
      stylusInkHighlight: mix(stylusInkHighlight, other.stylusInkHighlight),
      surfaceElevated: mix(surfaceElevated, other.surfaceElevated),
      borderStrong: mix(borderStrong, other.borderStrong),
    );
  }
}
