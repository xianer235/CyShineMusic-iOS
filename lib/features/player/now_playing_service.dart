import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/services/app_logger.dart';
import '../../core/storage/settings_store.dart';
import '../../core/ui/cover_image_source.dart';
import 'player_audio_handler.dart';
import 'player_controller.dart';

/// 系统「正在播放」面板（灵动岛 / 锁屏 / 控制中心）与桌面小组件的维护。
///
/// 只在 iOS 上生效。播放面板本身由系统根据 `MPNowPlayingInfoCenter` +
/// `MPRemoteCommandCenter` 自己绘制（audio_service 单一写入，按钮由
/// `PlaybackState.systemActions` 启用）；这里只做它做不到的部分：
///   · 资格兜底自检（`ensureNowPlaying`，见 ios/Runner/CyShineNowPlaying.swift）；
///   · 队列位置（`nowPlaying`）；
///   · 桌面小组件的共享数据与封面（`widgetUpdate` / `widgetPlayback`）。
///
/// 原生实现见 ios/Runner/CyShineNowPlayingBridge.swift。
///
/// ★ 不要再在这里添加 App 自建的实时活动（ActivityKit）卡片：它会和系统
///   「正在播放」面板重复出现，已整套删除（docs/04 第 61 条）。
final nowPlayingProvider = Provider<NowPlayingService>((ref) {
  final service = NowPlayingService(ref);
  ref.onDispose(service.dispose);
  return service;
});

/// 与 `musicHomeWidgetSyncProvider` 同样的作用：声明它就开始跟随播放状态。
final nowPlayingSyncProvider = Provider<void>((ref) {
  final service = ref.read(nowPlayingProvider);
  ref.listen<PlayerState>(playerControllerProvider, (_, state) {
    service.publish(state);
  }, fireImmediately: true);
});

class NowPlayingService {
  NowPlayingService(this._ref);

  static const MethodChannel _channel = MethodChannel(
    'cy_shine_music/now_playing',
  );

  final Ref _ref;
  bool _subscriptionsReady = false;
  String? _activeTrackId;
  bool? _lastWidgetPlaying;
  StreamSubscription<PlaybackState>? _playbackSubscription;
  StreamSubscription<Duration?>? _durationSubscription;

  Future<void> initialize() async {
    if (!Platform.isIOS) return;
    _attachListeners();
  }

  void _attachListeners() {
    if (_subscriptionsReady) return;
    _subscriptionsReady = true;
    final handler = _ref.read(playerAudioHandlerProvider);
    // 播放传输走 playbackState，曲目变化走 playerController。
    _playbackSubscription = handler.playbackState.listen(_onPlaybackState);
    // 时长通常比播放状态晚一步解析出来：到了之后补一次资格自检。
    _durationSubscription = handler.durationStream.listen(
      (_) => unawaited(_ensureNowPlaying()),
    );
  }

  // MARK: - 状态推送

  /// 曲目变化（可能是换歌，也可能是首次播放）。
  void publish(PlayerState state) {
    final track = state.track;
    if (track == null) {
      _reset();
      return;
    }
    final changed = track.id != _activeTrackId;
    _activeTrackId = track.id;
    // 锁屏 / 控制中心 / 灵动岛的播放面板由 MPNowPlayingInfoCenter 驱动，
    // 先无条件维护（自检 + 队列位置），与桌面小组件互不影响。
    unawaited(() async {
      await _ensureNowPlaying(force: changed);
      await _pushNowPlaying(force: changed);
      if (changed) {
        await AppLogger.logIosMediaSession('track-change');
      }
    }());
    if (changed) {
      _lastWidgetPlaying = state.playing;
      unawaited(_pushWidgetTrack(track, playing: state.playing));
    } else if (state.playing != _lastWidgetPlaying) {
      _lastWidgetPlaying = state.playing;
      unawaited(_pushWidgetPlayback(state.playing));
    }
  }

  void _onPlaybackState(PlaybackState state) {
    if (_ref.read(playerControllerProvider).track == null) {
      _reset();
      return;
    }
    unawaited(_ensureNowPlaying());
    unawaited(_pushNowPlaying());
  }

  void _reset() {
    _activeTrackId = null;
    _lastWidgetPlaying = null;
    // 锁屏卡片的去重签名也要清掉，否则下次播放同一首歌时会因为
    // 「签名没变」而不再写 nowPlayingInfo，卡片就停在停止态。
    _nowPlayingSignature = null;
    _nowPlayingCheckedAt = null;
    _nowPlayingReportSignature = null;
  }

  // MARK: - 桌面小组件

  /// 换歌时把曲目信息与封面推给原生，写进 App Group 让桌面小组件显示。
  Future<void> _pushWidgetTrack(
    PlayerTrack track, {
    required bool playing,
  }) async {
    final trackId = track.id;
    final cover = await _coverPayload(track);
    // 等待封面期间又换了歌：这次作废，别让旧歌覆盖新歌。
    if (_activeTrackId != trackId) return;
    try {
      await _channel.invokeMethod<void>('widgetUpdate', {
        'trackId': trackId,
        'title': track.title,
        'artist': track.artist,
        'playing': playing,
        ...cover,
      });
    } on MissingPluginException {
      // 测试环境 / 旧包没有这个方法：静默跳过，不影响播放。
    } catch (error) {
      await AppLogger.write('widget', '桌面小组件数据写入失败: $error');
    }
  }

  Future<void> _pushWidgetPlayback(bool playing) async {
    try {
      await _channel.invokeMethod<void>('widgetPlayback', {
        'playing': playing,
      });
    } on MissingPluginException {
      // 静默跳过。
    } catch (error) {
      await AppLogger.write('widget', '桌面小组件播放状态写入失败: $error');
    }
  }

  Future<Map<String, dynamic>> _coverPayload(PlayerTrack track) async {
    try {
      final embedded = await _ref
          .read(playerAudioHandlerProvider)
          .cacheArtwork(track.coverBytes);
      final cover =
          embedded?.toString() ??
          CoverImageSource.normalizeUrl(track.coverUrl, size: 512) ??
          '';
      return {
        'cover': cover,
        'headers': CoverImageSource.headersFor(cover) ?? {},
      };
    } catch (error) {
      await AppLogger.write('widget', '封面处理失败: $error');
      return {'cover': '', 'headers': <String, String>{}};
    }
  }

  // MARK: - 锁屏 / 控制中心的队列位置

  String? _nowPlayingSignature;

  /// 上一次「Now Playing 资格自检」的时间，用来把通道调用节流到 3 秒一次。
  DateTime? _nowPlayingCheckedAt;
  String? _nowPlayingReportSignature;

  /// 系统播放（锁屏 / 控制中心 / 灵动岛）的资格自检。
  ///
  /// 苹果的三条硬性前提（见 ios/Runner/CyShineNowPlaying.swift 头部）：
  /// 非混音的音频会话、至少一条远程命令、`MPNowPlayingInfoCenter` 里有主信息。
  /// 这些主要靠 audio_service（单一写入方）；这里只做它做不到的两件事：
  /// 会话被改坏了就校正回来，以及它一个字都没写进来时补一条。
  ///
  /// 节流到 3 秒：播放状态变化本来就不密，再密也没必要每次都过一遍通道。
  Future<void> _ensureNowPlaying({bool force = false}) async {
    if (!Platform.isIOS) return;
    final now = DateTime.now();
    final checkedAt = _nowPlayingCheckedAt;
    if (!force &&
        checkedAt != null &&
        now.difference(checkedAt) < const Duration(seconds: 3)) {
      return;
    }
    _nowPlayingCheckedAt = now;
    final payload = _payload();
    if (payload == null) return;
    final mix = _ref.read(settingsProvider).allowMixWithOthers;
    try {
      final result = await _channel
          .invokeMapMethod<String, dynamic>('ensureNowPlaying', {
            ...payload,
            'mixWithOthers': mix,
          })
          .timeout(const Duration(seconds: 2));
      await _reportNowPlaying(result, payload);
    } on MissingPluginException {
      // 旧包没有这个方法：静默跳过，不影响播放。
    } catch (error) {
      await AppLogger.write('now-playing', '资格自检失败: $error');
    }
  }

  /// 把自检结果落成一行日志 —— **只记值得看的情况**，否则每次状态变化都刷。
  Future<void> _reportNowPlaying(
    Map<String, dynamic>? result,
    Map<String, dynamic> payload,
  ) async {
    if (result == null) return;
    final written = result['written'] == true;
    final commands = (result['commands'] as num?)?.toInt();
    final reason = result['reason']?.toString();
    final mixBlocked = reason == 'mixWithOthers';
    final noCommands = commands == 0;
    if (!written && !mixBlocked && !noCommands) return;

    final signature = [payload['trackId'], written, commands, reason].join('|');
    if (signature == _nowPlayingReportSignature) return;
    _nowPlayingReportSignature = signature;

    if (mixBlocked) {
      await AppLogger.write(
        'now-playing',
        '设置里开着「允许与其他 App 同时播放」：系统不会把本 App 当成正在播放的 App，'
            '锁屏 / 控制中心 / 灵动岛不显示面板。这是系统行为，关掉该开关即可',
      );
      return;
    }
    if (written) {
      await AppLogger.write(
        'now-playing',
        'audio_service 没有写入锁屏主信息，已用同一份播放数据补写'
            '（会话=${result['session']} 远程命令=${commands ?? '?'}项 '
            '封面=${result['artwork'] == true ? '有' : '无'}）',
      );
      return;
    }
    await AppLogger.write(
      'now-playing',
      '远程命令 0 项：audio_service 还没接管播放，系统不会给锁屏 / 控制中心面板',
    );
  }

  /// 只补 `MPNowPlayingInfoCenter` 里 audio_service 不写的两个队列字段。
  ///
  /// 卡片本身（标题 / 歌手 / 专辑 / 时长 / 封面 / 进度 / 播放态）全部由
  /// audio_service 通过同一个 center 写入 —— 这是 Apple 规范
  /// （Becoming a now playable app）要求的**单一写入方**。
  ///
  /// 这里只发队列位置，原生侧做「读—改—写」，换歌或队列变化时才发一次。
  Future<void> _pushNowPlaying({bool force = false}) async {
    if (!Platform.isIOS) return;
    final payload = _payload();
    if (payload == null) return;

    final signature = [
      payload['trackId'],
      payload['queueIndex'],
      payload['queueCount'],
    ].join('|');
    if (!force && signature == _nowPlayingSignature) return;

    try {
      final applied = await _channel.invokeMethod<bool>('nowPlaying', {
        'trackId': payload['trackId'],
        'queueIndex': payload['queueIndex'],
        'queueCount': payload['queueCount'],
      });
      // 原生还没拿到主信息（audio_service 尚未写 nowPlayingInfo）时不缓存签名，
      // 下一次播放状态推送会再试一次。
      _nowPlayingSignature = (applied ?? true) ? signature : null;
    } on MissingPluginException {
      // 旧包没有这个方法：静默跳过，不影响播放。
    } catch (error) {
      await AppLogger.write('now-playing', '队列信息写入失败: $error');
    }
  }

  /// 计算要推给原生的载荷（标题 / 歌手 / 进度 / 队列位置）。
  Map<String, dynamic>? _payload() {
    final audioHandler = _ref.read(playerAudioHandlerProvider);
    final playback = audioHandler.playbackState.value;
    final state = _ref.read(playerControllerProvider);
    final track = state.track;
    if (track == null) return null;

    final playing =
        playback.playing &&
        playback.processingState != AudioProcessingState.idle &&
        playback.processingState != AudioProcessingState.completed &&
        playback.processingState != AudioProcessingState.error;

    // audio_service 的 updatePosition 是「上次更新时的位置」，
    // 播放中要按经过时间补上，否则系统进度条会落后。
    var positionMs = playback.updatePosition.inMilliseconds;
    if (playing) {
      final elapsed = DateTime.now()
          .difference(playback.updateTime)
          .inMilliseconds;
      if (elapsed > 0) positionMs += elapsed;
    }
    // 时长在 MediaItem 上，不在 PlaybackState 上；而且往往播放开始后才解析出来。
    final durationMs =
        audioHandler.duration?.inMilliseconds ??
        audioHandler.mediaItem.value?.duration?.inMilliseconds ??
        0;
    if (positionMs < 0) positionMs = 0;
    if (durationMs > 0 && positionMs > durationMs) positionMs = durationMs;

    return {
      'trackId': track.id,
      'title': track.title,
      'artist': track.artist,
      'durationMs': durationMs,
      'positionMs': positionMs,
      'playing': playing,
      // 系统播放面板的队列位置（N / M，CarPlay 用）。
      'queueIndex': state.queue.isEmpty
          ? 0
          : state.queueIndex.clamp(0, state.queue.length - 1).toInt(),
      'queueCount': state.queue.length,
    };
  }

  void dispose() {
    unawaited(_playbackSubscription?.cancel());
    _playbackSubscription = null;
    unawaited(_durationSubscription?.cancel());
    _durationSubscription = null;
  }
}
