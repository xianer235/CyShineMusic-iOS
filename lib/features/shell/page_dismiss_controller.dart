import 'dart:async';

import 'package:flutter/animation.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../../theme/app_motion.dart';

/// 二级页「下拉收起」的位移状态。
///
/// 只负责位移与阈值判定，不碰路由：关闭动作由 [onDismiss] 交回页面壳处理，
/// 这样箭头与手势可以走同一条关闭逻辑（[shellDismissPage]）。
///
/// 判定按**屏高比例**而不是固定像素：固定 96px 在 iPhone 上只有 1/8 屏高，
/// 手指动一点点就关掉，比系统 sheet 灵敏太多。现在要拖过约 1/4 屏高，
/// 或者真的甩一下（速度门槛也一并提高，轻推不算甩）。
class PageDismissController extends ChangeNotifier {
  PageDismissController({
    required TickerProvider vsync,
    required this.onDismiss,
  }) {
    _animation = AnimationController(vsync: vsync)
      ..addListener(_tick);
    _curve = CurvedAnimation(
      parent: _animation,
      curve: AppMotion.emphasizedDecelerate,
    );
  }

  /// `fromDrag` 用于让路由跳过「卡片收回」的反向动画。
  final Future<void> Function({required bool fromDrag}) onDismiss;

  /// 拖过视口高度的这个比例才收起。1/4 屏高接近系统 sheet 的手感；
  /// 调小会变得「一碰就走」，调大会让人以为拖不动。
  static const double dismissRatio = 0.26;

  /// 甩动关闭的速度门槛（px/s）。700 太低，日常轻推就能过。
  static const double dismissVelocity = 1100;

  /// 只靠速度关闭时，至少要有这点位移，否则点一下头图抬起就会关页。
  static const double _velocityMinOffset = 40;

  /// 视口未知时的兜底阈值，避免 prepare 未调用时一松手就关。
  static const double _fallbackThreshold = 240;

  static const double _settleMs = 220;
  static const double _commitMs = 180;

  late final AnimationController _animation;
  late final CurvedAnimation _curve;
  Tween<double>? _tween;

  double _viewport = 0;
  double _offset = 0;
  bool _dragging = false;
  bool _busy = false;
  bool _disposed = false;

  double get offset => _offset;

  /// 视觉进度：遮罩与缩放很快饱和，避免出现「整页半透明」的观感。
  double get progress => (_offset / 320).clamp(0.0, 1.0);

  bool get dragging => _dragging;

  /// 页面壳在布局时把视口高度交进来，作为滑出的总行程。
  void prepare(double viewport) {
    if (viewport > 0) _viewport = viewport;
  }

  void start() {
    if (_busy) return;
    _animation.stop();
    _dragging = true;
    notifyListeners();
  }

  void drag(double dy) {
    if (_busy || !_dragging) return;
    // 前 3/4 屏高完全跟手，之后加重阻尼，避免把页面拖出屏幕外还滑不动。
    final free = _viewport * 0.75;
    final damped = _offset < free ? dy : dy * 0.2;
    _offset = (_offset + damped).clamp(0.0, _viewport);
    notifyListeners();
  }

  void end(double velocity) {
    if (_busy || !_dragging) return;
    _dragging = false;
    final threshold = _viewport > 0
        ? _viewport * dismissRatio
        : _fallbackThreshold;
    final shouldDismiss =
        _offset >= threshold ||
        (velocity >= dismissVelocity && _offset > _velocityMinOffset);
    if (shouldDismiss) {
      unawaited(_commit());
    } else {
      unawaited(_settle());
    }
  }

  void cancel() {
    if (_busy) return;
    _dragging = false;
    unawaited(_settle());
  }

  /// 返回箭头：不做位移动画，直接交给路由。
  Future<void> dismissNow() => onDismiss(fromDrag: false);

  Future<void> _settle() async {
    if (_offset <= 0) {
      notifyListeners();
      return;
    }
    await _run(to: 0, milliseconds: _settleMs, curve: AppMotion.emphasizedDecelerate);
  }

  Future<void> _commit() async {
    _busy = true;
    await _run(
      to: _viewport,
      milliseconds: _commitMs,
      curve: AppMotion.emphasizedAccelerate,
    );
    try {
      await onDismiss(fromDrag: true);
    } finally {
      if (!_disposed) {
        _offset = 0;
        _busy = false;
        notifyListeners();
      }
    }
  }

  Future<void> _run({
    required double to,
    required double milliseconds,
    required Curve curve,
  }) async {
    _animation.stop();
    _animation.duration = Duration(milliseconds: milliseconds.round());
    _tween = Tween<double>(begin: _offset, end: to);
    _curve.curve = curve;
    try {
      await _animation.forward(from: 0);
    } finally {
      _tween = null;
    }
  }

  void _tick() {
    final tween = _tween;
    if (tween == null) return;
    _offset = tween.evaluate(_curve);
    notifyListeners();
  }

  void reset() {
    _animation.stop();
    _tween = null;
    _offset = 0;
    _dragging = false;
    _busy = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _animation.dispose();
    _curve.dispose();
    super.dispose();
  }
}
