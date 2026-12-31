import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

/// iOS 原生动画手感统一常量与组件。
///
/// iOS 的动效语言：交互动画是弹簧物理（可中断、带初速、轻微过冲），
/// 转场是 (0.32, 0.72, 0, 1) 的强减速曲线。全 App 共用这一套，
/// 避免各处 Curves 混杂导致「不像原生」。
abstract final class IosMotion {
  /// iOS sheet / 转场曲线（UIKit 系统转场同款贝塞尔）。
  static const Curve sheetCurve = Cubic(0.32, 0.72, 0, 1);

  /// 交互弹簧：刚度 400、阻尼比 0.85，轻微过冲后收稳。
  static const SpringDescription spring = SpringDescription(
    mass: 1,
    stiffness: 400,
    damping: 34, // 2*sqrt(400)*0.85
  );

  /// 更柔的弹簧（大面积元素：迷你播放器、卡片）。
  static const SpringDescription softSpring = SpringDescription(
    mass: 1,
    stiffness: 300,
    damping: 29.4, // 2*sqrt(300)*0.85
  );

  static const Duration fast = Duration(milliseconds: 250);
  static const Duration standard = Duration(milliseconds: 350);
  static const Duration slow = Duration(milliseconds: 500);

  /// Sheet 弹出动画样式（showModalBottomSheet 的 sheetAnimationStyle）。
  static const AnimationStyle sheetStyle = AnimationStyle(
    curve: sheetCurve,
    duration: Duration(milliseconds: 420),
    reverseCurve: Cubic(0.32, 0.72, 0, 1),
    reverseDuration: Duration(milliseconds: 320),
  );
}

/// 按压弹簧缩放：按下缩到 [pressedScale]，松开弹簧回弹（轻微过冲）。
/// 用 Listener 只监听指针不消费手势，内部按钮的点按/语义不受影响。
class SpringPressable extends StatefulWidget {
  const SpringPressable({
    super.key,
    required this.child,
    this.pressedScale = 0.92,
    this.enabled = true,
  });

  final Widget child;
  final double pressedScale;
  final bool enabled;

  @override
  State<SpringPressable> createState() => _SpringPressableState();
}

class _SpringPressableState extends State<SpringPressable>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController.unbounded(
    vsync: this,
    value: 1,
  );

  void _springTo(double target) {
    _controller.animateWith(
      SpringSimulation(
        IosMotion.spring,
        _controller.value,
        target,
        _controller.velocity,
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return Listener(
      onPointerDown: (_) => _springTo(widget.pressedScale),
      onPointerUp: (_) => _springTo(1),
      onPointerCancel: (_) => _springTo(1),
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) => Transform.scale(
          scale: _controller.value,
          child: child,
        ),
        child: widget.child,
      ),
    );
  }
}

/// 出现动画：淡入 + 上移 8px，iOS 曲线。[delay] 做交错（每项 +30ms）。
class FadeSlideIn extends StatefulWidget {
  const FadeSlideIn({
    super.key,
    required this.child,
    this.delay = Duration.zero,
  });

  final Widget child;
  final Duration delay;

  @override
  State<FadeSlideIn> createState() => _FadeSlideInState();
}

class _FadeSlideInState extends State<FadeSlideIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: IosMotion.standard,
  );
  late final Animation<double> _curve = CurvedAnimation(
    parent: _controller,
    curve: IosMotion.sheetCurve,
  );

  @override
  void initState() {
    super.initState();
    if (widget.delay == Duration.zero) {
      _controller.forward();
    } else {
      Future<void>.delayed(widget.delay, () {
        if (mounted) _controller.forward();
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _curve,
      builder: (context, child) => Opacity(
        opacity: _curve.value,
        child: Transform.translate(
          offset: Offset(0, 8 * (1 - _curve.value)),
          child: child,
        ),
      ),
      child: widget.child,
    );
  }
}
