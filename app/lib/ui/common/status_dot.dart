// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

import 'package:flutter/material.dart';

import '../theme/motion.dart';
import '../theme/semantic_colors.dart';

/// 状态语义。业务层把自己的枚举(引擎状态、远程连接状态)映射到这里。
enum StatusTone {
  /// 运行中 / 已连接。
  ok,

  /// 启动中 / 连接中 / 安装中(会呼吸)。
  busy,

  /// 降级、需要注意。
  warn,

  /// 失败 / 已崩溃。
  error,

  /// 已停止 / 未连接。
  idle,
}

/// 状态圆点。[StatusTone.busy] 时缓慢呼吸(透明度 1 ↔ 0.35)。
///
/// 颜色**不是唯一信号**:旁边总要配文字("运行中"/"已停止"),
/// 色弱用户和读屏都靠文字。
class StatusDot extends StatefulWidget {
  const StatusDot({super.key, required this.tone, this.size = 8});

  final StatusTone tone;
  final double size;

  static Color colorFor(BuildContext context, StatusTone tone) {
    final colors = WorkspacePilotColors.of(context);
    return switch (tone) {
      StatusTone.ok => colors.success,
      StatusTone.busy => Theme.of(context).colorScheme.primary,
      StatusTone.warn => colors.warning,
      StatusTone.error => colors.danger,
      StatusTone.idle => Theme.of(context).colorScheme.outline,
    };
  }

  @override
  State<StatusDot> createState() => _StatusDotState();
}

class _StatusDotState extends State<StatusDot> with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(StatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    if (widget.tone == StatusTone.busy && !AppMotion.reduced(context)) {
      if (!_pulse.isAnimating) _pulse.repeat();
    } else {
      _pulse
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = StatusDot.colorFor(context, widget.tone);
    final busy = widget.tone == StatusTone.busy && !AppMotion.reduced(context);
    if (!busy) {
      return Container(
        width: widget.size,
        height: widget.size,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      );
    }
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.square(widget.size),
        painter: _RadarDotPainter(pulse: _pulse, color: color),
      ),
    );
  }
}

class _RadarDotPainter extends CustomPainter {
  _RadarDotPainter({required this.pulse, required this.color}) : super(repaint: pulse);

  final Animation<double> pulse;
  final Color color;
  final Paint _haloPaint = Paint()..style = PaintingStyle.fill;
  final Paint _corePaint = Paint()..style = PaintingStyle.fill;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2;
    final t = Curves.easeOutCubic.transform(pulse.value);
    final haloScale = 1.0 + 1.55 * t;
    final haloAlpha = (1.0 - t) * 0.55;
    final coreAlpha = 0.68 + 0.32 * (1.0 - (pulse.value - 0.5).abs() * 2);

    _haloPaint.color = color.withValues(alpha: haloAlpha);
    canvas.drawCircle(center, r * haloScale, _haloPaint);

    _corePaint.color = color.withValues(alpha: coreAlpha);
    canvas.drawCircle(center, r, _corePaint);
  }

  @override
  bool shouldRepaint(_RadarDotPainter old) => old.color != color || old.pulse != pulse;
}
