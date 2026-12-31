import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

/// 带阻尼感的滑杆：手指拖动设定目标值，显示值（thumb 位置与
/// onChanged 下发的参数）以临界阻尼弹簧平滑追赶，约 150-200ms
/// 跟上，有明显「黏滞」手感但不拖沓。松手后继续滑行到目标，
/// 到达后才触发 onChangeEnd（带最终目标值持久化）。
/// 跨整十百分比刻度时轻震（selectionClick）。
class DampedSlider extends StatefulWidget {
  const DampedSlider({
    super.key,
    required this.value,
    this.min = 0,
    this.max = 1,
    this.onChanged,
    this.onChangeEnd,
  });

  final double value;
  final double min;
  final double max;

  /// null 表示禁用（灰显不可拖），与 Slider 语义一致。
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;

  @override
  State<DampedSlider> createState() => _DampedSliderState();
}

class _DampedSliderState extends State<DampedSlider>
    with TickerProviderStateMixin {
  // 弹簧物理：a = k·(target-display) - c·v，c = 2√k 临界阻尼
  // （略欠阻尼 ζ≈0.92 留一点弹性）。k=380 → ω≈19.5rad/s，
  // 稳定时间约 4/ω≈205ms，拖动滞后感明显但跟手。
  static const double _stiffness = 380;
  static const double _damping = 36;

  late final Ticker _ticker;
  double _display = 0;
  double _target = 0;
  double _velocity = 0;
  bool _dragging = false;
  bool _pendingEnd = false;
  Duration _lastTick = Duration.zero;
  int _lastDecile = 0;

  bool get _enabled => widget.onChanged != null;

  @override
  void initState() {
    super.initState();
    _display = widget.value.clamp(widget.min, widget.max);
    _target = _display;
    _lastDecile = (_display * 10).floor();
    _ticker = createTicker(_onTick);
  }

  @override
  void didUpdateWidget(DampedSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 外部值变化（切预设/档案）：非拖动时直接同步，不做动画，
    // 避免预设切换时滑杆慢慢爬。拖动/滑行中忽略——父级回传的
    // 本就是我们 onChanged 发出的阻尼值。
    if (_dragging || _pendingEnd) return;
    final next = widget.value.clamp(widget.min, widget.max);
    if ((next - _display).abs() > 0.0005) {
      _display = next;
      _target = next;
      _velocity = 0;
      _lastDecile = (_display * 10).floor();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _ensureTicker() {
    if (!_ticker.isActive) {
      _lastTick = Duration.zero;
      _ticker.start();
    }
  }

  void _onTick(Duration elapsed) {
    if (_lastTick == Duration.zero) {
      _lastTick = elapsed;
      return;
    }
    var dt = (elapsed - _lastTick).inMicroseconds / 1e6;
    _lastTick = elapsed;
    if (dt <= 0) return;
    if (dt > 0.032) dt = 0.032; // 卡顿帧不让弹簧跳变
    final accel =
        _stiffness * (_target - _display) - _damping * _velocity;
    _velocity += accel * dt;
    _display += _velocity * dt;
    final lo = widget.min;
    final hi = widget.max;
    if (_display < lo) {
      _display = lo;
      if (_velocity < 0) _velocity = 0;
    } else if (_display > hi) {
      _display = hi;
      if (_velocity > 0) _velocity = 0;
    }
    _emitChanged();
    final settled = (_target - _display).abs() < 0.001 &&
        _velocity.abs() < 0.02;
    if (settled) {
      _display = _target;
      _velocity = 0;
      _ticker.stop();
      if (_pendingEnd) {
        _pendingEnd = false;
        widget.onChanged?.call(_target);
        widget.onChangeEnd?.call(_target);
      }
    }
    if (mounted) setState(() {});
  }

  void _emitChanged() {
    widget.onChanged?.call(_display);
    // 跨整十百分比刻度轻震：value*100 的十位变化。
    final decile = (_display * 10).floor();
    if (decile != _lastDecile) {
      _lastDecile = decile;
      HapticFeedback.selectionClick();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Slider(
      value: _display.clamp(widget.min, widget.max),
      min: widget.min,
      max: widget.max,
      onChanged: _enabled
          ? (value) {
              _dragging = true;
              _pendingEnd = false;
              _target = value;
              _ensureTicker();
            }
          : null,
      onChangeEnd: _enabled
          ? (value) {
              _dragging = false;
              _target = value;
              // 已滑行到位则立即收尾，否则等弹簧到达再 onChangeEnd。
              if ((_target - _display).abs() < 0.001) {
                _display = _target;
                _velocity = 0;
                widget.onChanged?.call(_target);
                widget.onChangeEnd?.call(_target);
              } else {
                _pendingEnd = true;
                _ensureTicker();
              }
            }
          : null,
    );
  }
}
