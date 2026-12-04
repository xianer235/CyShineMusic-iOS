import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/track_key.dart';
import '../services/app_logger.dart';
import 'gateway_client.dart';
import 'gateway_models.dart';
import 'gateway_track_mapper.dart';
import 'track_probe.dart';

/// 网关曲目 → 探测结果表的 key。
///
/// 和播放队列用同一套 id（`<音源>:<歌曲 id>:remote`），播放器拿到探测结果
/// 可以直接当队列 id 用，不需要再翻译一次。
///
/// 平台不在已知五个之内、或没有 id 时返回 null：这类曲目根本没法提交探测。
String? gatewayTrackProbeKey(GatewayTrack track) {
  final source = musicSourceFromGateway(track.source);
  final id = track.id.trim();
  if (source == null || id.isEmpty) return null;
  return remoteTrackKey(source.code, id);
}

/// 列表曲目的可播性探测。
///
/// 目的只有一个：把「播到才发现没源」提前到「列表里就能看到」，
/// 这样顺序播放不用在坏歌上各等一次 1~4 秒超时。
///
/// 结论只放内存 + 网关缓存：网关能播 12 小时、不能播 6 小时，
/// 重开页面命中缓存几乎不花时间，所以 App 侧不需要再存一份到磁盘。
class TrackProbeController extends Notifier<Map<String, TrackProbeResult>> {
  /// 单批数量。网关上限 50，这里留余量：一首歌探测失败要重试换源，
  /// 批太大容易撞上整批超时，反而多出一堆 unknown。
  static const int batchSize = 30;

  final Set<String> _inflight = <String>{};

  /// 网关没有这个接口（旧镜像）时置位，本次会话不再白试。
  bool _unavailable = false;

  @override
  Map<String, TrackProbeResult> build() {
    ref.onDispose(_inflight.clear);
    return const <String, TrackProbeResult>{};
  }

  /// 查一首歌的结论。没探过返回 null（界面按「未知」处理，不显示任何标记）。
  TrackProbeResult? resultOf(GatewayTrack track) {
    final key = gatewayTrackProbeKey(track);
    if (key == null) return null;
    return state[key];
  }

  /// 探测一批曲目。[force] 为 true 时忽略已有结论与网关缓存。
  ///
  /// 不做「全量重探」：已经探过的直接跳过，滚动加载新一页时只探新增的那些。
  Future<void> probe(
    Iterable<GatewayTrack> tracks, {
    bool force = false,
  }) async {
    if (_unavailable) return;
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;

    // 网关 key 与队列 key 的对照。返回结果用的是网关自己的写法（netease:123）。
    final todo = <GatewayTrack>[];
    final keyMap = <String, String>{};
    for (final track in tracks) {
      final queueKey = gatewayTrackProbeKey(track);
      if (queueKey == null) continue;
      if (_inflight.contains(queueKey)) continue;
      if (!force && state.containsKey(queueKey)) continue;
      if (keyMap.containsKey('${track.source}:${track.id}')) continue;
      keyMap['${track.source}:${track.id}'] = queueKey;
      todo.add(track);
    }
    if (todo.isEmpty) return;

    for (var start = 0; start < todo.length; start += batchSize) {
      final end = math.min(start + batchSize, todo.length);
      final batch = todo.sublist(start, end);
      final batchKeys = batch
          .map(gatewayTrackProbeKey)
          .whereType<String>()
          .toList();
      _inflight.addAll(batchKeys);
      try {
        final results = await client.probeTracks(batch, force: force);
        _apply(results, keyMap);
      } on GatewayException catch (error) {
        // 旧网关没有这个接口：功能不可用，但不该影响播放，也不再反复请求。
        if (error.kind == GatewayErrorKind.notFound) {
          _unavailable = true;
        }
        unawaited(
          AppLogger.write(
            'track-probe',
            '探测失败(${error.kind.name}): ${error.message}',
          ),
        );
      } catch (error) {
        unawaited(AppLogger.write('track-probe', '探测异常: $error'));
      } finally {
        _inflight.removeAll(batchKeys);
      }
    }
  }

  void _apply(
    Map<String, TrackProbeResult> results,
    Map<String, String> keyMap,
  ) {
    if (results.isEmpty) return;
    final next = Map<String, TrackProbeResult>.from(state);
    var changed = false;
    results.forEach((gatewayKey, result) {
      final queueKey = keyMap[gatewayKey];
      if (queueKey == null) return;
      // unknown 不下结论：已有结论保留，没有就继续显示未知。
      if (result.state == TrackProbeState.unknown) return;
      final previous = next[queueKey];
      if (previous != null && previous.state == result.state) return;
      next[queueKey] = result;
      changed = true;
    });
    if (changed) state = Map<String, TrackProbeResult>.unmodifiable(next);
  }
}

final trackProbeProvider =
    NotifierProvider<TrackProbeController, Map<String, TrackProbeResult>>(
      TrackProbeController.new,
    );
