import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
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

/// 二级页面转场：接近 UIKit UINavigationController push。
///
/// 继承 [CupertinoPageTransitionsBuilder] 而非自绘平移：右滑返回手势
/// （左边缘拖动驱动 pop）与出场页视差位移（约 -1/3 宽）都由父类
/// 提供，手势逻辑是 Flutter 私有实现、无法经 PageTransitionsBuilder
/// 拿到 route 的手势 controller 自行移植，继承是保留手势的唯一稳妥路。
///
/// 在父类之上补三件原生细节：
/// 1. 曲线重映射：animation/secondaryAnimation 先经 [IosMotion.sheetCurve]
///    再交给父类。MaterialPageRoute 时长固定 300ms 无法经 builder 改，
///    强减速曲线下前段快、尾段缓落，体感接近原生约 350ms 弹簧收尾，
///    不再是匀速平移的生硬感。返回（reverse）同曲线反向自然。
/// 2. 入场页左边缘投影：随进度渐隐，页面到位后不留边线。
/// 3. 出场页压暗：secondaryAnimation 驱动黑色 overlay 0→0.12，
///    与视差位移同曲线，层次感与原生一致。
/// 原生 push 无缩放，故不加缩放。
class IosPageTransitionsBuilder extends CupertinoPageTransitionsBuilder {
  const IosPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: IosMotion.sheetCurve,
      reverseCurve: IosMotion.sheetCurve,
    );
    final curvedSecondary = CurvedAnimation(
      parent: secondaryAnimation,
      curve: IosMotion.sheetCurve,
      reverseCurve: IosMotion.sheetCurve,
    );
    // 投影与压暗叠在 child 上再交给父类：父类负责平移/视差/手势，
    // 装饰随页面一起移动（投影在入场页左边缘、压暗盖在出场页上）。
    final decorated = AnimatedBuilder(
      animation: Listenable.merge([curved, curvedSecondary]),
      builder: (context, inner) {
        final t = curved.value.clamp(0.0, 1.0);
        final dim = 0.12 * curvedSecondary.value.clamp(0.0, 1.0);
        return DecoratedBox(
          decoration: BoxDecoration(
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.25 * (1 - t * t)),
                blurRadius: 24,
                offset: const Offset(-6, 0),
              ),
            ],
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              inner!,
              if (dim > 0)
                IgnorePointer(
                  child: ColoredBox(
                    color: Colors.black.withValues(alpha: dim),
                  ),
                ),
            ],
          ),
        );
      },
      child: child,
    );
    return super.buildTransitions(
      route,
      context,
      curved,
      curvedSecondary,
      decorated,
    );
  }
}
