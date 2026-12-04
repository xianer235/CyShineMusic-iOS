import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'app_logger.dart';

/// 界面健康度采样：把"掉帧突发"记进日志。
///
/// 为什么要它：真机上报"展开菜单就卡"时，光看代码猜不出是布局太重、绘制太
/// 重还是主线程被别的活占住。这里只在连续掉帧时写一条聚合记录（帧数、最差
/// 一帧、构建/绘制各占多久、所在路由），频率上限 8 秒一次，不刷屏。
///
/// 注意：Flutter 的帧耗时回调在 release 包里数据不全，所以这份诊断主要服务
/// debug / profile 包——也就是开发期真机验证用的那种包。
class UiHealth {
  UiHealth._();

  /// 一帧超过这个时长就算掉帧（60Hz 下 16.7ms 是预算，33ms 已经是掉两帧）。
  static const Duration frameBudget = Duration(milliseconds: 33);

  /// 连续掉帧停下来这么久，认为一次突发结束，落一条日志。
  static const Duration burstQuiet = Duration(milliseconds: 700);

  /// 两次日志之间的最小间隔。
  static const Duration logInterval = Duration(seconds: 8);

  static bool _installed = false;
  static String? _route;

  static int _frames = 0;
  static Duration _worst = Duration.zero;
  static Duration _worstBuild = Duration.zero;
  static Duration _worstRaster = Duration.zero;
  static DateTime? _lastLogAt;
  static Timer? _quietTimer;

  /// 当前页面路由，用来把掉帧归到具体页面。
  static void setRoute(String? route) => _route = route;

  /// 额外的诊断取值方（目前接音频引擎）。掉帧记录落盘时顺带取一次，
  /// 这样"卡顿"和"滋声"能不能对上号，一眼就能看出来。
  static Future<String> Function()? audioProbe;

  static void install() {
    if (_installed) return;
    _installed = true;
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  static void _onTimings(List<FrameTiming> timings) {
    for (final timing in timings) {
      final span = timing.totalSpan;
      if (span <= frameBudget) continue;
      _frames += 1;
      if (span > _worst) _worst = span;
      final build = timing.buildDuration;
      if (build > _worstBuild) _worstBuild = build;
      final raster = timing.rasterDuration;
      if (raster > _worstRaster) _worstRaster = raster;
    }
    if (_frames == 0) return;
    _quietTimer?.cancel();
    _quietTimer = Timer(burstQuiet, _flush);
  }

  static void _flush() {
    _quietTimer = null;
    if (_frames == 0) return;
    final frames = _frames;
    final worst = _worst;
    final worstBuild = _worstBuild;
    final worstRaster = _worstRaster;
    _frames = 0;
    _worst = Duration.zero;
    _worstBuild = Duration.zero;
    _worstRaster = Duration.zero;

    final now = DateTime.now();
    final last = _lastLogAt;
    if (last != null && now.difference(last) < logInterval) return;
    _lastLogAt = now;
    unawaited(
      _write(
        describe(
          frames: frames,
          worst: worst,
          worstBuild: worstBuild,
          worstRaster: worstRaster,
          route: _route,
        ),
      ),
    );
  }

  /// 先取音频快照再落盘；取值失败不影响掉帧记录本身。
  static Future<void> _write(String base) async {
    final probe = audioProbe;
    var extra = '';
    if (probe != null) {
      try {
        extra = await probe();
      } catch (_) {
        extra = 'bass=unavailable';
      }
    }
    await AppLogger.write('ui-perf', extra.isEmpty ? base : '$base $extra');
  }

  /// 拼一条可读的记录；构建与绘制分开写，便于判断是布局问题还是绘制问题。
  @visibleForTesting
  static String describe({
    required int frames,
    required Duration worst,
    required Duration worstBuild,
    required Duration worstRaster,
    String? route,
  }) {
    return 'jank_burst frames=$frames '
        'worstMs=${worst.inMilliseconds} '
        'buildMs=${worstBuild.inMilliseconds} '
        'rasterMs=${worstRaster.inMilliseconds} '
        'route=${route ?? 'unknown'}';
  }
}
