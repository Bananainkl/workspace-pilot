// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

/// Official Google Material 3 Expressive 6-token spring motion scheme.
///
/// Material 3 Expressive separates motion into two physics families:
/// - **Spatial springs** (`fastSpatial`, `defaultSpatial`, `slowSpatial`) drive
///   position, size, scale, rotation, and shape morphing with controlled bounce.
/// - **Effects springs** (`fastEffects`, `defaultEffects`, `slowEffects`) drive
///   opacity, color, and tonal elevation with critical damping (`ratio: 1.0`)
///   and strictly zero overshoot.
///
/// Two official presets are provided:
/// - [M3ExpressiveMotionScheme.expressive] (default in Workspace Pilot):
///   Spatial `(800, 0.6)`, `(380, 0.8)`, `(200, 0.8)`;
///   Effects `(3800, 1.0)`, `(1600, 1.0)`, `(800, 1.0)`.
/// - [M3ExpressiveMotionScheme.standard] (reduced-bounce utilitarian preset):
///   Spatial `(1400, 0.9)`, `(700, 0.9)`, `(300, 0.9)`;
///   Effects `(3800, 1.0)`, `(1600, 1.0)`, `(800, 1.0)`.
@immutable
class M3ExpressiveMotionScheme extends ThemeExtension<M3ExpressiveMotionScheme> {
  const M3ExpressiveMotionScheme({
    required this.isExpressive,
    required this.fastSpatial,
    required this.defaultSpatial,
    required this.slowSpatial,
    required this.fastEffects,
    required this.defaultEffects,
    required this.slowEffects,
  });

  /// Official Google Material 3 Expressive spring scheme.
  factory M3ExpressiveMotionScheme.expressive() => M3ExpressiveMotionScheme(
    isExpressive: true,
    fastSpatial: AppMotion.expressiveFastSpatial,
    defaultSpatial: AppMotion.expressiveDefaultSpatial,
    slowSpatial: AppMotion.expressiveSlowSpatial,
    fastEffects: AppMotion.expressiveFastEffects,
    defaultEffects: AppMotion.expressiveDefaultEffects,
    slowEffects: AppMotion.expressiveSlowEffects,
  );

  /// Official Google Material 3 Standard spring scheme (reduced bounce).
  factory M3ExpressiveMotionScheme.standard() => M3ExpressiveMotionScheme(
    isExpressive: false,
    fastSpatial: AppMotion.standardFastSpatial,
    defaultSpatial: AppMotion.standardDefaultSpatial,
    slowSpatial: AppMotion.standardSlowSpatial,
    fastEffects: AppMotion.expressiveFastEffects,
    defaultEffects: AppMotion.expressiveDefaultEffects,
    slowEffects: AppMotion.expressiveSlowEffects,
  );

  final bool isExpressive;
  final SpringDescription fastSpatial;
  final SpringDescription defaultSpatial;
  final SpringDescription slowSpatial;
  final SpringDescription fastEffects;
  final SpringDescription defaultEffects;
  final SpringDescription slowEffects;

  static M3ExpressiveMotionScheme of(BuildContext context) =>
      Theme.of(context).extension<M3ExpressiveMotionScheme>() ?? M3ExpressiveMotionScheme.expressive();

  @override
  M3ExpressiveMotionScheme copyWith({
    bool? isExpressive,
    SpringDescription? fastSpatial,
    SpringDescription? defaultSpatial,
    SpringDescription? slowSpatial,
    SpringDescription? fastEffects,
    SpringDescription? defaultEffects,
    SpringDescription? slowEffects,
  }) => M3ExpressiveMotionScheme(
    isExpressive: isExpressive ?? this.isExpressive,
    fastSpatial: fastSpatial ?? this.fastSpatial,
    defaultSpatial: defaultSpatial ?? this.defaultSpatial,
    slowSpatial: slowSpatial ?? this.slowSpatial,
    fastEffects: fastEffects ?? this.fastEffects,
    defaultEffects: defaultEffects ?? this.defaultEffects,
    slowEffects: slowEffects ?? this.slowEffects,
  );

  @override
  M3ExpressiveMotionScheme lerp(ThemeExtension<M3ExpressiveMotionScheme>? other, double t) {
    if (other is! M3ExpressiveMotionScheme) return this;
    return t < 0.5 ? this : other;
  }
}

/// 动效 token — 严格遵循 Google Material 3 Expressive 物理弹簧规范。
///
/// - **Spatial（空间弹簧）**：用于位移、缩放、形状形变、按钮组联动挤压，允许受控有机回弹；
/// - **Effects（效果弹簧）**：用于透明度、颜色、色调层级，临界阻尼（ratio = 1.0），零过冲；
/// - 系统开启「移除动画」时，用 [of] 取时长返回 0；循环动画用 [reduced] 判断后停在静止帧。
abstract final class AppMotion {
  /// 按压缩放、水波起始;列表里按压显现前的等待,和显现后至少停留的时长。
  static const press = Duration(milliseconds: 90);

  /// 淡入淡出、图标交叉切换、复制成功对勾。
  static const quick = Duration(milliseconds: 160);

  /// 小块展开收起、列表项进出。
  static const standard = Duration(milliseconds: 240);

  /// 思考块 / 工具行的折叠展开(大块高度变化,慢一拍才不"啪"一下)。
  static const collapse = Duration(milliseconds: 280);

  /// 胶囊变形(顶栏展开、模型选择)、抽屉落位。
  static const emphasized = Duration(milliseconds: 340);

  /// 底部弹层进 / 出(showModalBottomSheet 只认时长)。
  static const sheetIn = Duration(milliseconds: 420);
  static const sheetOut = Duration(milliseconds: 300);

  /// 弹层停稳后,模糊透出来。
  static const glassIn = Duration(milliseconds: 120);

  /// 页面级过场、安装步骤切换。
  static const slow = Duration(milliseconds: 480);

  /// 环境呼吸(安装进度光晕、连接中的状态点)。
  static const breath = Duration(milliseconds: 2400);

  /// 标准缓动(M3 standard,Workspace Pilot Web 的 cubic-bezier(.4,0,.2,1) 同族)。
  static const std = Easing.standard;

  /// 进场:快出慢停。
  static const enter = Easing.emphasizedDecelerate;

  /// 退场:慢起快走。
  static const exit = Easing.emphasizedAccelerate;

  /// 折叠展开。
  static const collapseCurve = Curves.easeInOutCubic;

  /// 滑行:抽屉、胶囊位移这类"跟手后落位"的运动,长尾减速。
  static const glide = Cubic(0.32, 0.72, 0.0, 1.0);

  // ── Exact Official Google Material 3 Expressive 6-Token Spring Physics ──
  // Spatial springs carry controlled organic overshoot for position, size,
  // scale, rotation & shape morphing; Effects springs are critically damped
  // (ratio = 1.0) for opacity, color & tonal elevation (zero overshoot).

  /// M3 Expressive Fast Spatial (`stiffness: 800`, `dampingRatio: 0.6`):
  /// small interactive components — buttons, switches, chips, connected button
  /// group neighbor compression, split-button chevron, press release bounce.
  static final expressiveFastSpatial = SpringDescription.withDampingRatio(
    mass: 1.0,
    stiffness: 800.0,
    ratio: 0.6,
  );

  /// M3 Expressive Default Spatial (`stiffness: 380`, `dampingRatio: 0.8`):
  /// medium-scale components — cards, sheets, dock, drawers, dialogs, command
  /// palette, staggered entrance, expressive 7-shape loading indicator beat.
  static final expressiveDefaultSpatial = SpringDescription.withDampingRatio(
    mass: 1.0,
    stiffness: 380.0,
    ratio: 0.8,
  );

  /// M3 Expressive Slow Spatial (`stiffness: 200`, `dampingRatio: 0.8`):
  /// full-screen transitions — route push, hero container reveal, large panes.
  static final expressiveSlowSpatial = SpringDescription.withDampingRatio(
    mass: 1.0,
    stiffness: 200.0,
    ratio: 0.8,
  );

  /// M3 Expressive Fast Effects (`stiffness: 3800`, `dampingRatio: 1.0`):
  /// critically damped color/opacity micro-changes (hover, pressed tint, icons).
  static final expressiveFastEffects = SpringDescription.withDampingRatio(
    mass: 1.0,
    stiffness: 3800.0,
    ratio: 1.0,
  );

  /// M3 Expressive Default Effects (`stiffness: 1600`, `dampingRatio: 1.0`):
  /// critically damped opacity, tonal elevation, and scrim fades.
  static final expressiveDefaultEffects = SpringDescription.withDampingRatio(
    mass: 1.0,
    stiffness: 1600.0,
    ratio: 1.0,
  );

  /// M3 Expressive Slow Effects (`stiffness: 800`, `dampingRatio: 1.0`):
  /// critically damped full-screen veil, background dim, and theme blends.
  static final expressiveSlowEffects = SpringDescription.withDampingRatio(
    mass: 1.0,
    stiffness: 800.0,
    ratio: 1.0,
  );

  // ── Exact Official Google Material 3 Standard Spring Scheme (reduced bounce) ──

  /// M3 Standard Fast Spatial (`stiffness: 1400`, `dampingRatio: 0.9`).
  static final standardFastSpatial = SpringDescription.withDampingRatio(
    mass: 1.0,
    stiffness: 1400.0,
    ratio: 0.9,
  );

  /// M3 Standard Default Spatial (`stiffness: 700`, `dampingRatio: 0.9`).
  static final standardDefaultSpatial = SpringDescription.withDampingRatio(
    mass: 1.0,
    stiffness: 700.0,
    ratio: 0.9,
  );

  /// M3 Standard Slow Spatial (`stiffness: 300`, `dampingRatio: 0.9`).
  static final standardSlowSpatial = SpringDescription.withDampingRatio(
    mass: 1.0,
    stiffness: 300.0,
    ratio: 0.9,
  );

  // ── Precomputed SpringCurves for implicit / duration-driven Flutter APIs ──

  static final expressiveFastSpatialCurve = SpringCurve(expressiveFastSpatial, within: 0.003);
  static final expressiveSpatialCurve = SpringCurve(expressiveDefaultSpatial, within: 0.003);
  static SpringCurve get expressiveDefaultSpatialCurve => expressiveSpatialCurve;
  static final expressiveSlowSpatialCurve = SpringCurve(expressiveSlowSpatial, within: 0.005);

  /// Effects curves clamp to `[0, 1]` as a defensive float guard so they are
  /// always 100% safe for [FadeTransition] / [Opacity] / [Color.lerp].
  static final expressiveFastEffectsCurve = SpringCurve(expressiveFastEffects, within: 0.003, clamp: true);
  static final expressiveDefaultEffectsCurve = SpringCurve(expressiveDefaultEffects, within: 0.003, clamp: true);
  static final expressiveSlowEffectsCurve = SpringCurve(expressiveSlowEffects, within: 0.004, clamp: true);

  // ── Standard bounce-free landing springs (exact contract for standard tier) ──

  /// 标准档按压落位（无回弹，150ms）。
  static final pressSpring = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 150),
  );

  /// 标准档尺寸/位置落位（无回弹，350ms）。
  static final layoutSpring = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 350),
  );

  /// 跟手之后的无越界落位：弹层、边缘手势松手（无回弹，500ms）。
  static final sheetSpring = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 500),
  );

  /// 甩出去的抽屉：轻快回弹（500ms, bounce 0.15）。
  static final flingSpring = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 500),
    bounce: 0.15,
  );

  // ── 灵动 / Expressive 档弹簧：严格对齐官方 Material 3 Expressive 6 令牌 ──

  /// 松手回弹：精确采用 M3 Expressive Fast Spatial (`800 / 0.6`)。
  static final releaseSpring = expressiveFastSpatial;

  /// 对话框弹出：精确采用 M3 Expressive Default Spatial (`380 / 0.8`)。
  static final popSpring = expressiveDefaultSpatial;

  /// 分段控件与按钮组滑块落位：精确采用 M3 Expressive Fast Spatial (`800 / 0.6`)。
  static final thumbSpring = expressiveFastSpatial;

  /// 刚发出的气泡与错峰列表入场：精确采用 M3 Expressive Default Spatial (`380 / 0.8`)。
  static final riseSpring = expressiveDefaultSpatial;

  /// 同一批弹簧的曲线版：给只认「曲线 + 时长」的接口。
  static final popCurve = SpringCurve(popSpring, within: 0.01);
  static final thumbCurve = SpringCurve(thumbSpring, within: 0.002);
  static final riseCurve = SpringCurve(riseSpring, within: 0.002);

  /// 弹簧从 [from] 带着速度 [velocity] 落到 [to],准确停在 [to] 上。
  ///
  /// [landing]:落点看得见。朝落点冲得太快时,回弹为 0 的弹簧也会越过去再回来,
  /// 所以速度封顶在刚好不越过的那一档(只对回弹为 0 的弹簧成立)。落点在屏幕外
  /// (页面离场、弹层落下)或控制器边界会截住时传 false,手指多快就多快。
  ///
  /// [extent]:这段运动一共多少单位(比例控制器是 1,按像素算的传像素数)。差 0.1%
  /// 就算到位,不等速度归零:默认容差下肉眼早停了,路由和手势还在等。
  static SpringSimulation settle(
    SpringDescription spring,
    double from,
    double to,
    double velocity, {
    bool landing = true,
    double extent = 1,
  }) {
    var start = velocity;
    if (landing) {
      final limit = (to - from) * spring.damping / (2 * spring.mass);
      start = limit > 0 ? math.min(velocity, limit) : math.max(velocity, limit);
    }
    return SpringSimulation(
      spring,
      from,
      to,
      start,
      snapToEnd: true,
      tolerance: Tolerance(distance: 0.001 * extent, velocity: double.infinity),
    );
  }

  /// 拉过头时的橡皮筋:手指拉出 [x],东西只走这么多,越拉越沉,不会超过 [limit]。
  static double rubberBand(double x, {double limit = 48}) => (1 - 1 / (x * 0.55 / limit + 1)) * limit;

  /// 页面级的步骤切换(引导各步、启动页 → 主页)。
  static const page = Duration(milliseconds: 300);

  /// 二级页推入 / 推出。
  static const push = Duration(milliseconds: 380);

  /// 灵动 / Expressive 档二级页转场时长（留足丝滑长尾减速空间，杜绝硬切）。
  static const pushFluid = Duration(milliseconds: 420);

  /// 首次出现的列表逐项错开(≤ 30ms,只错开前 [staggerLimit] 项)。
  static const stagger = Duration(milliseconds: 30);
  static const staggerLimit = 8;

  /// 首次出现时上移的距离(逻辑像素)。
  static const rise = 8.0;

  /// 按压缩放:M3 Expressive 富有弹性感的按压形变。
  static const pressScale = 0.955;

  /// 弹层升起:快出、长尾减速,像有一点阻尼;不回弹。
  static const sheetRise = Cubic(0.2, 0.9, 0.25, 1.0);

  /// 弹层收起(作为 reverseCurve 使用:反向播放时先慢后快)。
  static const sheetFall = Curves.easeOutCubic;

  /// 灵动 / Expressive 动效开关([AppMotionScope])，系统移除动画时一定为 false。
  static bool fluid(BuildContext context) =>
      !reduced(context) && (context.dependOnInheritedWidgetOfExactType<AppMotionScope>()?.fluid ?? false);

  /// Android 17 接入 ClampingScrollPhysics 驱动 StretchingOverscrollIndicator 丝滑拉伸回弹；
  /// iOS / macOS 保留快速减速原生 BouncingScrollPhysics。
  static ScrollPhysics? scrollPhysics(BuildContext context) {
    if (!fluid(context)) return null;
    final platform = Theme.of(context).platform;
    if (platform == TargetPlatform.iOS || platform == TargetPlatform.macOS) {
      return const BouncingScrollPhysics(
        decelerationRate: ScrollDecelerationRate.fast,
        parent: AlwaysScrollableScrollPhysics(),
      );
    }
    return const ClampingScrollPhysics(parent: AlwaysScrollableScrollPhysics());
  }

  /// 系统是否要求减少动画。
  static bool reduced(BuildContext context) => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  /// 按系统设置取时长:要求减少动画时返回 0。
  static Duration of(BuildContext context, Duration duration) => reduced(context) ? Duration.zero : duration;
}

/// 告诉子树当前是不是灵动档([AppMotion.fluid])。挂在 `MaterialApp.builder` 里;
/// 树上没有它(测试、独立预览)就是标准档。
class AppMotionScope extends InheritedWidget {
  const AppMotionScope({super.key, required this.fluid, required super.child});

  final bool fluid;

  @override
  bool updateShouldNotify(AppMotionScope oldWidget) => fluid != oldWidget.fluid;
}

/// 把弹簧换算成曲线,给只认「曲线 + 时长」的接口([AnimatedSwitcher]、
/// [AnimationStyle]、隐式动画)。[duration] 是弹簧肉眼停稳要多久,配套传给接口。
///
/// Spatial 弹簧回弹时取值会超过 1:只能用于位移、缩放、形状形变，不能用于透明度；
/// Effects 弹簧传 `clamp: true`，保证输出严格落在 `[0, 1]`。
class SpringCurve extends Curve {
  /// [within]:离终点多近算停稳。
  SpringCurve(SpringDescription spring, {double within = 0.002, bool clamp = false})
    : this._(SpringSimulation(spring, 0, 1, 0), within, clamp);

  SpringCurve._(this._simulation, double within, this._clamp) : _seconds = _settleSeconds(_simulation, within);

  final SpringSimulation _simulation;
  final double _seconds;
  final bool _clamp;

  /// 配套的动画时长。
  Duration get duration => Duration(microseconds: (_seconds * Duration.microsecondsPerSecond).round());

  /// 进入 [within] 之内且不再离开的时刻。
  static double _settleSeconds(SpringSimulation simulation, double within) {
    const step = 0.004;
    var last = step;
    for (var t = step; t < 4; t += step) {
      if ((simulation.x(t) - 1).abs() > within) last = t + step;
    }
    return last;
  }

  @override
  double transformInternal(double t) {
    final x = _simulation.x(t * _seconds);
    return _clamp ? x.clamp(0.0, 1.0) : x;
  }
}
