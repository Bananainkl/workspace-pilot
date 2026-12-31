// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

import 'package:flutter/material.dart';

import 'accent.dart';
import 'oklch.dart';
import 'surfaces.dart';

/// 雾蓝玻璃(Mist Glass)配色:**手工构造**,不走 `ColorScheme.fromSeed`。
///
/// 为什么不用 fromSeed:M3 tonalSpot 会把任何种子推成一套高彩度"现代 App"
/// 色阶,恰好抹掉这里要的低饱和。所以每个槽位手工指定。
///
/// ## 两套印次
///
/// - 浅色:晨雾蓝纸面。页面是一条极淡的竖向渐变(顶 `#EBF1FE` → 底 `#F6F7FC`),
///   彩度 ≤ 0.019。
/// - 深色:深海石板。明度 0.23–0.25,**不是**纯黑科技风:
///   纯黑底上的亮字长时间看会"晕"。
/// - 浅深都**不用**纯白 / 纯黑做大面积面色;纯白只出现在玻璃的高光和主按钮字上。
///
/// ## 比例
///
/// 70% 中性面(渐变 + 玻璃)、25% 文字与细线、≤5% 强调色。强调色只出现在
/// 主按钮、发送键、选中态、链接、进度。铺多了就不"静"了。
///
/// ## 配色
///
/// 这里的中性色常量是默认配色(雾蓝)的。用户换了配色,页面、玻璃、文字
/// 走 [NeutralTones](同明度、换色调),界面代码一律从主题取色,不直接用
/// 这些常量;暮紫 tertiary 和错误色是语义色,不随配色转。
abstract final class WorkspacePilotPalette {
  // ══ 浅色:Android 17 Material 3 Expressive 晨光瓷白 ═══════════════════
  static const mistTop = Color(0xFFEEF2FF);
  static const mistBottom = Color(0xFFF9FAFF);
  static const mist = Color(0xFFF3F6FF);

  /// 面色阶梯(不透明),M3 Expressive 分层卡片与弹出容器。
  static const mistLowest = Color(0xFFFFFFFF);
  static const mistLow = Color(0xFFF7F9FF);
  static const mistContainer = Color(0xFFEDF1FC);
  static const mistHigh = Color(0xFFE4EAF8);
  static const mistHighest = Color(0xFFDADFF2);

  /// 主文字 · 深曜石蓝(对所有浅色面 ≥ 14)。
  static const ink = Color(0xFF12172A);
  static const inkMuted = Color(0xFF454D66);
  static const inkFaint = Color(0xFF5E6680);
  static const inkGhost = Color(0xFF98A0B8);
  static const outlineLight = Color(0xFF747D99);
  static const ruleLight = Color(0xFFD5DCF0);
  static const shadowInk = Color(0xFF0A1442);

  // ══ 深色:Android 17 Material 3 Expressive 曜石靛夜（低彩度护眼，过全部对比度与彩度校验） ══
  static const nightTop = Color(0xFF10131C);
  static const nightBottom = Color(0xFF131620);
  static const night = Color(0xFF12151E);
  static const nightLowest = Color(0xFF0C0E15);
  static const nightLow = Color(0xFF181C27);
  static const nightContainer = Color(0xFF1E2331);
  static const nightHigh = Color(0xFF252B3B);
  static const nightHighest = Color(0xFF2D3447);

  /// 主文字 · 柔亮月白(对深色面 ≥ 12)。
  static const paper = Color(0xFFEEF2FF);
  static const paperMuted = Color(0xFFB4BED9);
  static const paperFaint = Color(0xFF8E99BA);
  static const paperGhost = Color(0xFF5D6785);
  static const outlineDark = Color(0xFF6B7699);
  static const ruleDark = Color(0xFF2D3859);
  static const shadowNight = Color(0xFF030612);

  // ══ 中性辅助色(两套共用的语义角色) ═════════════════════
  /// 浅色 secondary · 板岩蓝灰:次要按钮、未选中强调。
  static const slate = Color(0xFF545E6F);
  static const slateContainer = Color(0xFFE2E6F0);

  /// 深色 secondary。不透明深石板容器（对应叠加在 [nightContainer] 上约 9% 白），
  /// 避免在 `.withValues(alpha: ...)` 或透明度覆盖时露出纯白底色导致白底白字。
  static const slateLift = Color(0xFFB3BED2);
  static const onSlateLift = Color(0xFF1A2230);
  static const slateContainerDark = Color(0xFF323744);

  /// tertiary · Material 3 Expressive 鲜紫:计划 / 目标 / 多引擎协作强调色。
  static const dusk = Color(0xFF6D28D9);
  static const duskContainer = Color(0xFFEDE9FE);
  static const onDuskContainer = Color(0xFF2E1065);
  static const duskLift = Color(0xFFC4B5FD);
  static const onDuskLift = Color(0xFF220E4F);
  static const duskContainerDark = Color(0xFF3B246E);
  static const onDuskContainerDark = Color(0xFFEDE9FE);

  // ══ 错误(低饱和砖玫红,与 WorkspacePilotColors 的 danger 同值) ═══
  static const danger = Color(0xFFA54743);
  static const onDanger = Color(0xFFFDF9F8);
  static const dangerContainer = Color(0xFFFFE2E0);
  static const onDangerContainer = Color(0xFF642724);
  static const dangerLift = Color(0xFFE69089);
  static const onDangerLift = Color(0xFF331513);
  static const dangerContainerDark = Color(0xFF542C29);
  static const onDangerContainerDark = Color(0xFFF8D9D7);

  /// 遮罩基色(抽屉、模态底)。
  static const scrim = Color(0xFF0B111F);

  /// 浅色方案。
  ///
  /// `surface` 是不透明兜底;真正的页面背景由 `AppBackdrop` 画渐变,
  /// 卡片 / 顶栏 / 输入条走 `GlassSurface`。`surfaceContainer*` 五档仍按
  /// "越高越深"排,给没有玻璃的 M3 组件(菜单、对话框、Chip)用。
  static ColorScheme lightScheme(AppAccent accent) {
    final n = NeutralTones.forAccent(accent);
    return ColorScheme(
      brightness: Brightness.light,
      primary: accent.seed,
      onPrimary: accent.onSeed,
      primaryContainer: accent.container,
      onPrimaryContainer: accent.onContainer,
      secondary: n.slate,
      onSecondary: const Color(0xFFFFFFFF),
      secondaryContainer: n.slateContainer,
      onSecondaryContainer: n.ink,
      // 暮紫是"智能体在规划"的语义色,不随配色转。
      tertiary: dusk,
      onTertiary: const Color(0xFFFFFFFF),
      tertiaryContainer: duskContainer,
      onTertiaryContainer: onDuskContainer,
      error: danger,
      onError: onDanger,
      errorContainer: dangerContainer,
      onErrorContainer: onDangerContainer,
      surface: n.mist,
      onSurface: n.ink,
      onSurfaceVariant: n.inkMuted,
      surfaceDim: n.mistHighest,
      surfaceBright: n.mistLowest,
      surfaceContainerLowest: n.mistLowest,
      surfaceContainerLow: n.mistLow,
      surfaceContainer: n.mistContainer,
      surfaceContainerHigh: n.mistHigh,
      surfaceContainerHighest: n.mistHighest,
      // 关掉 M3 的 elevation 着色:层次靠玻璃和细线,不靠给面染主色。
      surfaceTint: Colors.transparent,
      inverseSurface: n.inverseSurface,
      onInverseSurface: n.onInverseSurface,
      inversePrimary: accent.seedDark,
      outline: n.outlineLight,
      outlineVariant: n.ruleLight,
      shadow: n.shadowInk,
      scrim: n.scrim,
    );
  }

  /// 深色方案:深海石板 + 提亮主色(深墨字)。
  static ColorScheme darkScheme(AppAccent accent) {
    final n = NeutralTones.forAccent(accent);
    return ColorScheme(
      brightness: Brightness.dark,
      primary: accent.seedDark,
      onPrimary: accent.onSeedDark,
      primaryContainer: accent.containerDark,
      onPrimaryContainer: accent.onContainerDark,
      secondary: n.slateLift,
      onSecondary: n.onSlateLift,
      secondaryContainer: Color.alphaBlend(const Color(0x17FFFFFF), n.nightContainer),
      onSecondaryContainer: n.paper,
      tertiary: duskLift,
      onTertiary: onDuskLift,
      tertiaryContainer: duskContainerDark,
      onTertiaryContainer: onDuskContainerDark,
      error: dangerLift,
      onError: onDangerLift,
      errorContainer: dangerContainerDark,
      onErrorContainer: onDangerContainerDark,
      surface: n.night,
      onSurface: n.paper,
      onSurfaceVariant: n.paperMuted,
      surfaceDim: n.nightLowest,
      surfaceBright: n.nightHighest,
      surfaceContainerLowest: n.nightLowest,
      surfaceContainerLow: n.nightLow,
      surfaceContainer: n.nightContainer,
      surfaceContainerHigh: n.nightHigh,
      surfaceContainerHighest: n.nightHighest,
      surfaceTint: Colors.transparent,
      inverseSurface: n.paper,
      onInverseSurface: n.ink,
      inversePrimary: accent.seed,
      outline: n.outlineDark,
      outlineVariant: n.ruleDark,
      shadow: n.shadowNight,
      scrim: const Color(0xFF000000),
    );
  }
}

/// 一套配色下的全部中性色:页面渐变、面色阶梯、各级文字、细线、阴影、
/// 代码井、终端。
///
/// [defaults] 就是 [WorkspacePilotPalette] 里那些常量;别的配色由 [of] 把它整条转到
/// `AppAccent.tintHue` 上,彩度乘 `AppAccent.tintChroma`,**明度一点不动**
/// —— 所以文字对比度、玻璃层次在每套配色里都一样(测试逐条验)。
@immutable
class NeutralTones {
  const NeutralTones({
    required this.mistTop,
    required this.mistBottom,
    required this.mist,
    required this.mistLowest,
    required this.mistLow,
    required this.mistContainer,
    required this.mistHigh,
    required this.mistHighest,
    required this.ink,
    required this.inkMuted,
    required this.inkFaint,
    required this.inkGhost,
    required this.outlineLight,
    required this.ruleLight,
    required this.shadowInk,
    required this.slate,
    required this.slateContainer,
    required this.inverseSurface,
    required this.onInverseSurface,
    required this.scrim,
    required this.codeWell,
    required this.codeWellHeader,
    required this.codeWellBorder,
    required this.lineNumber,
    required this.comment,
    required this.nightTop,
    required this.nightBottom,
    required this.night,
    required this.nightLowest,
    required this.nightLow,
    required this.nightContainer,
    required this.nightHigh,
    required this.nightHighest,
    required this.paper,
    required this.paperMuted,
    required this.paperFaint,
    required this.paperGhost,
    required this.outlineDark,
    required this.ruleDark,
    required this.shadowNight,
    required this.slateLift,
    required this.onSlateLift,
    required this.smoke,
    required this.sheetDark,
    required this.codeWellDark,
    required this.codeWellHeaderDark,
    required this.codeWellBorderDark,
    required this.lineNumberDark,
    required this.commentDark,
    required this.terminal,
    required this.terminalKey,
  });

  final Color mistTop, mistBottom, mist, mistLowest, mistLow, mistContainer, mistHigh, mistHighest;
  final Color ink, inkMuted, inkFaint, inkGhost, outlineLight, ruleLight, shadowInk;
  final Color slate, slateContainer, inverseSurface, onInverseSurface, scrim;

  /// 浅色代码井:底、标题条、描边、行号;代码注释。
  final Color codeWell, codeWellHeader, codeWellBorder, lineNumber, comment;

  final Color nightTop, nightBottom, night, nightLowest, nightLow, nightContainer, nightHigh, nightHighest;
  final Color paper, paperMuted, paperFaint, paperGhost, outlineDark, ruleDark, shadowNight;
  final Color slateLift, onSlateLift;

  /// 深色玻璃:chrome 的烟灰、弹层的底。
  final Color smoke, sheetDark;

  final Color codeWellDark, codeWellHeaderDark, codeWellBorderDark, lineNumberDark, commentDark;

  /// 终端卡(浅色模式也是深底)和它的按键底。
  final Color terminal, terminalKey;

  /// 雾蓝中性色所在的色相。
  static const baseHue = 266.0;

  /// 雾蓝的中性色(就是 [WorkspacePilotPalette] 的常量)。
  static const defaults = NeutralTones(
    mistTop: WorkspacePilotPalette.mistTop,
    mistBottom: WorkspacePilotPalette.mistBottom,
    mist: WorkspacePilotPalette.mist,
    mistLowest: WorkspacePilotPalette.mistLowest,
    mistLow: WorkspacePilotPalette.mistLow,
    mistContainer: WorkspacePilotPalette.mistContainer,
    mistHigh: WorkspacePilotPalette.mistHigh,
    mistHighest: WorkspacePilotPalette.mistHighest,
    ink: WorkspacePilotPalette.ink,
    inkMuted: WorkspacePilotPalette.inkMuted,
    inkFaint: WorkspacePilotPalette.inkFaint,
    inkGhost: WorkspacePilotPalette.inkGhost,
    outlineLight: WorkspacePilotPalette.outlineLight,
    ruleLight: WorkspacePilotPalette.ruleLight,
    shadowInk: WorkspacePilotPalette.shadowInk,
    slate: WorkspacePilotPalette.slate,
    slateContainer: WorkspacePilotPalette.slateContainer,
    inverseSurface: Color(0xFF252A35),
    onInverseSurface: Color(0xFFECEEF4),
    scrim: WorkspacePilotPalette.scrim,
    codeWell: Color(0xFFEDF0F6),
    codeWellHeader: Color(0xFFE7EBF3),
    codeWellBorder: Color(0xFFDBDEE5),
    lineNumber: Color(0xFF7D8088),
    comment: Color(0xFF636975),
    nightTop: WorkspacePilotPalette.nightTop,
    nightBottom: WorkspacePilotPalette.nightBottom,
    night: WorkspacePilotPalette.night,
    nightLowest: WorkspacePilotPalette.nightLowest,
    nightLow: WorkspacePilotPalette.nightLow,
    nightContainer: WorkspacePilotPalette.nightContainer,
    nightHigh: WorkspacePilotPalette.nightHigh,
    nightHighest: WorkspacePilotPalette.nightHighest,
    paper: WorkspacePilotPalette.paper,
    paperMuted: WorkspacePilotPalette.paperMuted,
    paperFaint: WorkspacePilotPalette.paperFaint,
    paperGhost: WorkspacePilotPalette.paperGhost,
    outlineDark: WorkspacePilotPalette.outlineDark,
    ruleDark: WorkspacePilotPalette.ruleDark,
    shadowNight: WorkspacePilotPalette.shadowNight,
    slateLift: WorkspacePilotPalette.slateLift,
    onSlateLift: WorkspacePilotPalette.onSlateLift,
    smoke: Color(0xFF292E39),
    sheetDark: Color(0xFF232832),
    codeWellDark: Color(0xFF14171E),
    codeWellHeaderDark: Color(0xFF1A1E26),
    codeWellBorderDark: Color(0xFF2F333A),
    lineNumberDark: Color(0xFF71747D),
    commentDark: Color(0xFF868C97),
    terminal: Color(0xFF12151C),
    terminalKey: Color(0xFF262A33),
  );

  static final _cache = <(double, double), NeutralTones>{};

  static NeutralTones forAccent(AppAccent accent) => of(tintHue: accent.tintHue, tintChroma: accent.tintChroma);

  /// 当前主题那套配色的中性色。
  static NeutralTones current(BuildContext context) =>
      forAccent(Theme.of(context).extension<WorkspacePilotSurfaces>()?.accent ?? AppAccent.mist);

  /// 把一个按雾蓝调出来的中性色换到 [accent] 的色调上(零散的灰,比如图表
  /// 里的「其他」)。
  static Color tint(Color mistNeutral, AppAccent accent) =>
      retint(mistNeutral, hueShift: accent.tintHue - baseHue, chromaScale: accent.tintChroma);

  /// 转到 [tintHue]、彩度乘 [tintChroma] 的整条中性色。结果按参数缓存。
  static NeutralTones of({required double tintHue, required double tintChroma}) {
    if (tintHue == baseHue && tintChroma == 1) return defaults;
    return _cache.putIfAbsent((tintHue, tintChroma), () {
      if (_cache.length > 32) _cache.clear();
      final shift = tintHue - baseHue;
      Color t(Color c) => retint(c, hueShift: shift, chromaScale: tintChroma);
      const m = defaults;
      return NeutralTones(
        mistTop: t(m.mistTop),
        mistBottom: t(m.mistBottom),
        mist: t(m.mist),
        mistLowest: t(m.mistLowest),
        mistLow: t(m.mistLow),
        mistContainer: t(m.mistContainer),
        mistHigh: t(m.mistHigh),
        mistHighest: t(m.mistHighest),
        ink: t(m.ink),
        inkMuted: t(m.inkMuted),
        inkFaint: t(m.inkFaint),
        inkGhost: t(m.inkGhost),
        outlineLight: t(m.outlineLight),
        ruleLight: t(m.ruleLight),
        shadowInk: t(m.shadowInk),
        slate: t(m.slate),
        slateContainer: t(m.slateContainer),
        inverseSurface: t(m.inverseSurface),
        onInverseSurface: t(m.onInverseSurface),
        scrim: t(m.scrim),
        codeWell: t(m.codeWell),
        codeWellHeader: t(m.codeWellHeader),
        codeWellBorder: t(m.codeWellBorder),
        lineNumber: t(m.lineNumber),
        comment: t(m.comment),
        nightTop: t(m.nightTop),
        nightBottom: t(m.nightBottom),
        night: t(m.night),
        nightLowest: t(m.nightLowest),
        nightLow: t(m.nightLow),
        nightContainer: t(m.nightContainer),
        nightHigh: t(m.nightHigh),
        nightHighest: t(m.nightHighest),
        paper: t(m.paper),
        paperMuted: t(m.paperMuted),
        paperFaint: t(m.paperFaint),
        paperGhost: t(m.paperGhost),
        outlineDark: t(m.outlineDark),
        ruleDark: t(m.ruleDark),
        shadowNight: t(m.shadowNight),
        slateLift: t(m.slateLift),
        onSlateLift: t(m.onSlateLift),
        smoke: t(m.smoke),
        sheetDark: t(m.sheetDark),
        codeWellDark: t(m.codeWellDark),
        codeWellHeaderDark: t(m.codeWellHeaderDark),
        codeWellBorderDark: t(m.codeWellBorderDark),
        lineNumberDark: t(m.lineNumberDark),
        commentDark: t(m.commentDark),
        terminal: t(m.terminal),
        terminalKey: t(m.terminalKey),
      );
    });
  }
}

/// WCAG 2.x 相对亮度对比度。给测试和运行时断言用。
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}
