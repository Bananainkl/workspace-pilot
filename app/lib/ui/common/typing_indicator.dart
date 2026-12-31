import 'package:flutter/material.dart';

import '../fx/orbs/thinking_orb.dart';
import 'm3e_components.dart';

/// 等待首个 token 时的指示：采用 Material 3 Expressive 官方 7 形态形变加载指示器
/// （SoftBurst → Cookie9Sided → Pentagon → Pill → Cookie7Sided → Cookie4Sided → Oval），
/// 由 `expressiveDefaultSpatial`（380 / 0.8）弹簧驱动。
class TypingIndicator extends StatelessWidget {
  const TypingIndicator({super.key, this.color, this.state = OrbState.breathing});

  /// 指定墨色；默认跟随主题 `onPrimaryContainer` / `primary`。
  final Color? color;

  /// 保留兼容参数（用于上游调用点签名一致）。
  final OrbState state;

  @override
  Widget build(BuildContext context) {
    return M3ExpressiveLoadingIndicator(
      size: 24,
      contained: true,
      color: color,
    );
  }
}
