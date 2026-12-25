import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/services/app_logger.dart';
import '../../core/storage/favorite_store.dart';
import '../../core/storage/settings_store.dart';
import '../../core/ui/cover_image_source.dart';
import 'player_audio_handler.dart';
import 'player_controller.dart';

/// 灵动岛 / 锁屏实时活动（Live Activity）的驱动。
///
/// 只在 iOS 上生效，且系统「设置 → 栖弦 → 实时活动」打开时才真正工作。
/// 原生实现见 ios/Runner/CyShineLiveActivityBridge.swift，
/// 渲染见 ios/CyShineMusicWidget/CyShineLiveActivityWidget.swift。
///
/// 更新频率刻意压得很低：只在**换歌 / 播放暂停 / 跳转**时推一次。
/// 进度条由原生侧的 `ProgressView(timerInterval:)` 自己推进，
/// 所以不需要每秒推更新。
final liveActivityProvider = Provider<LiveActivityService>((ref) {
  final service = LiveActivityService(ref);
  ref.onDispose(service.dispose);
  return service;
});

/// 与 `musicHomeWidgetSyncProvider` 同样的作用：声明它就开始跟随播放状态。
final liveActivitySyncProvider = Provider<void>((ref) {
  final service = ref.read(liveActivityProvider);
  ref.listen<PlayerState>(playerControllerProvider, (_, state) {
    service.publish(state);
  }, fireImmediately: true);
  // 收藏状态不在 PlayerState 里，单独跟随：点卡片上的爱心后要立刻推一次
  // 更新，把「已收藏 / 未收藏」同步回卡片图标。
  ref.listen<Set<String>>(favoriteIdsProvider, (_, _) {
    // 没在播放时不推（收藏/取消收藏并不改变任何卡片）；有曲目时 publish
    // 会按签名去重，只在收藏态确实变了才发 update。
    final state = ref.read(playerControllerProvider);
    if (state.track == null) return;
    service.publish(state);
  });
  // 设置里的「灵动岛播放卡片」开关：关闭时收起已有活动，打开后立即补建。
  ref.listen<bool>(
    settingsProvider.select((settings) => settings.liveActivityEnabled),
    (_, enabled) => service.onEnabledChanged(enabled),
  );
});

class LiveActivityService with WidgetsBindingObserver {
  LiveActivityService(this._ref);

  static const MethodChannel _channel = MethodChannel(
    'cy_shine_music/live_activity',
  );

  final Ref _ref;
  bool _available = false;
  bool _checking = false;
  bool _subscriptionsReady = false;
  String? _activeTrackId;
  String? _lastSignature;
  StreamSubscription<PlaybackState>? _playbackSubscription;
  StreamSubscription<Duration?>? _durationSubscription;
  Future<void> _queue = Future<void>.value();

  /// App 已挂载、`onOpenPlayer` 已接好。此前收到的原生事件先排队。
  bool _appReady = false;
  final List<MethodCall> _deferredCalls = <MethodCall>[];

  /// 点灵动岛 / 锁屏卡片时把播放器推到前台。
  Future<void> Function()? onOpenPlayer;

  /// 点卡片上的「播放队列」按钮：打开播放页并弹出队列。
  Future<void> Function()? onShowPlayerQueue;

  /// App 设置里的「灵动岛播放卡片」开关；默认关闭。
  ///
  /// 关闭时不发起 / 不更新实时活动，也不去碰系统的实时活动授权与开关
  /// （避免一启动就弹通知权限）。系统「正在播放」卡片不归这里管，
  /// 仍由 audio_service + `_ensureNowPlaying` 照常维护。
  bool get _liveActivityEnabled =>
      Platform.isIOS && _ref.read(settingsProvider).liveActivityEnabled;

  Future<void> initialize() async {
    if (!Platform.isIOS) return;
    _channel.setMethodCallHandler(_handleNativeCall);
    WidgetsBinding.instance.addObserver(this);
    // 监听与开关无关：即使不开实时活动，也要继续维护系统「正在播放」卡片
    // （时长晚解析出来时要补推一次）。
    _attachListeners();
    if (_liveActivityEnabled) {
      await _ensureAvailable();
      return;
    }
    // 之前开着时留下的活动（升级后默认关闭 / 开关刚关掉）在启动时收掉。
    unawaited(
      _channel.invokeMethod<void>('end').catchError((Object error) async {
        if (error is! MissingPluginException) {
          await AppLogger.write('live-activity', '启动清理残留活动失败: $error');
        }
      }),
    );
  }

  /// 设置页的开关变化时调用。
  void onEnabledChanged(bool enabled) {
    if (!Platform.isIOS) return;
    if (!enabled) {
      _cancelStopEnd();
      _endActivityOnly(force: true);
      _available = false;
      return;
    }
    // 打开后立刻检查系统开关并补建当前曲目的卡片（复用回前台的逻辑）。
    unawaited(_recheckAfterReturn());
  }

  /// 由 App 挂载时调用：放行启动期攒下的深链事件，并通知原生可以补发。
  Future<void> markAppReady() async {
    if (!Platform.isIOS || _appReady) return;
    _appReady = true;
    final deferred = List<MethodCall>.of(_deferredCalls);
    _deferredCalls.clear();
    try {
      // 原生侧冷启动时收到的 openPlayer / control 会在这里补发回 Dart。
      await _channel.invokeMethod<void>('activityReady');
    } on MissingPluginException {
      // 旧包没有这个方法：不影响现有流程。
    } catch (error) {
      await AppLogger.write('live-activity', 'activityReady 失败: $error');
    }
    for (final call in deferred) {
      await _handleNativeCall(call);
    }
  }

  /// 用户可能是「去设置里打开实时活动 / 通知」再切回来。
  ///
  /// 只靠播放状态变化触发重查是不够的：一直在放歌时状态可能长时间不变，
  /// 用户会以为「打开了也没用」。回到前台强制复查一次，并补推当前曲目。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    unawaited(_recheckAfterReturn());
  }

  Future<void> _recheckAfterReturn() async {
    if (!_liveActivityEnabled) {
      // 开关关着时回到前台只做清理：不建活动，也不去问系统开关。
      _endActivityOnly(force: true);
      return;
    }
    await _ensureAvailable(force: true);
    if (!_available) return;
    final state = _ref.read(playerControllerProvider);
    if (!state.hasTrack) return;
    final playback = _ref.read(playerAudioHandlerProvider).playbackState.value;
    if (!_shouldHoldActivity(playback)) {
      // 暂停期间回到前台不能再把活动建回来；顺手清掉可能残留的旧活动。
      _endActivityOnly(force: true);
      return;
    }
    // 每次回到前台都强制走一遍 start（原生对同一首会退化成更新）：
    // 活动可能被系统回收、被用户划掉，或后台换歌后只更新了内容还没重建。
    // 不强制推的话，签名没变就会被去重跳过，灵动岛一直空着。
    _activeStarted = false;
    _lastSignature = null;
    await _push(afterArtwork: true);
  }

  /// 检查系统的实时活动开关。
  ///
  /// 刻意做成可以反复调用：用户可能先播放、才想起来去
  /// 「设置 → 栖弦 → 实时活动」打开开关 —— 只在启动时检查一次的话，
  /// 就得重启 App 才生效，表现成「灵动岛怎么都不出现」。
  /// 每次播放状态变化都会重试一次，代价只是一次轻量通道调用。
  ///
  /// [force] 用于「通知授权刚被回答」这种外部状态变化的场景：
  /// 之前拿到过 false 而放弃了，必须强制重新判定一次。
  Future<void> _ensureAvailable({bool force = false}) async {
    if (!Platform.isIOS || (_available && !force) || _checking) return;
    if (!_liveActivityEnabled) {
      _available = false;
      return;
    }
    _checking = true;
    try {
      final supported =
          await _channel.invokeMethod<bool>('isSupported') ?? false;
      if (!supported) {
        await AppLogger.write(
          'live-activity',
          '系统未开启实时活动。检查两处：设置 → 栖弦 → 通知（必须允许，'
              '被拒时下面那一项根本不会出现），以及 设置 → Apps → 栖弦 → 实时活动',
        );
        _available = false;
        return;
      }
      final wasAvailable = _available;
      _available = true;
      _attachListeners();
      await AppLogger.write('live-activity', '实时活动已就绪');
      if (!wasAvailable) {
        // 首次可用（或刚被授权）时立刻补推一次当前曲目：publish 在
        // !_available 分支里只触发了这次检查，不会自己再回来推送。
        final state = _ref.read(playerControllerProvider);
        if (state.hasTrack) {
          final playback =
              _ref.read(playerAudioHandlerProvider).playbackState.value;
          if (_shouldHoldActivity(playback)) {
            unawaited(_push(afterArtwork: true));
          } else {
            // 启动时恢复出来的是暂停态：不能把灵动岛建起来，旧残留也清掉。
            _endActivityOnly(force: true);
          }
        }
      }
    } on MissingPluginException {
      _available = false;
    } catch (error) {
      _available = false;
      await AppLogger.write('live-activity', '初始化失败: $error');
    } finally {
      _checking = false;
    }
  }

  void _attachListeners() {
    if (_subscriptionsReady) return;
    _subscriptionsReady = true;
    final handler = _ref.read(playerAudioHandlerProvider);
    // 播放传输走 playbackState，曲目变化走 playerController。
    _playbackSubscription = handler.playbackState.listen(_onPlaybackState);
    // 时长通常比播放状态晚一步解析出来，进度条要靠这次更新才会出现。
    _durationSubscription = handler.durationStream.listen(
      (_) => unawaited(_push(afterArtwork: false)),
    );
  }

  // MARK: - 原生回调

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (!_appReady) {
      _deferredCalls.add(call);
      return true;
    }
    switch (call.method) {
      case 'control':
        final action = call.arguments as String? ?? '';
        // 串行化，避免连点灵动岛按钮时互相打断。
        _queue = _queue.then((_) => _control(action)).catchError((
          Object error,
        ) async {
          await AppLogger.write('live-activity', 'control 失败: $error');
        });
        return true;
      case 'openPlayer':
        await onOpenPlayer?.call();
        return true;
      case 'activityLost':
        // 原生监听到活动被系统结束（8 小时上限）或用户从锁屏划掉：
        // 清掉去重状态立刻重推。前台会新建活动；后台由原生记为待发起。
        _cancelStopEnd();
        if (_activeStarted) {
          _activeStarted = false;
          _lastSignature = null;
          final state = _ref.read(playerControllerProvider);
          if (state.hasTrack && _available) {
            unawaited(_push(afterArtwork: true));
          }
        }
        return true;
      case 'authorizationResolved':
        // 原生的通知授权弹窗刚被回答。此刻 areActivitiesEnabled 才翻成 true，
        // 立刻重新判定一次并把当前曲目推上去 —— 否则要等下一次播放状态变化
        // 才恢复，表现为「授权完了还是没反应，再播一次才有」。
        await _ensureAvailable(force: true);
        final state = _ref.read(playerControllerProvider);
        if (state.track != null) {
          final playback =
              _ref.read(playerAudioHandlerProvider).playbackState.value;
          if (_shouldHoldActivity(playback)) {
            _activeStarted = false;
            _lastSignature = null;
            await _push(afterArtwork: true);
          } else {
            _endActivityOnly(force: true);
          }
        }
        return true;
    }
    throw MissingPluginException('未知的实时活动方法: ${call.method}');
  }

  Future<void> _control(String action) async {
    _ref.read(liveActivitySyncProvider);
    final player = _ref.read(playerControllerProvider.notifier);
    await player.waitForSessionRestore();
    if (!_ref.read(playerControllerProvider).hasTrack) {
      await onOpenPlayer?.call();
      return;
    }
    switch (action) {
      case 'toggle':
        await player.toggle();
      case 'previous':
        await player.playPrevious();
      case 'next':
        await player.playNext();
      case 'favorite':
        await _toggleFavorite();
      case 'mode':
        player.cyclePlaybackMode();
      case 'queue':
        final openQueue = onShowPlayerQueue;
        if (openQueue != null) {
          await openQueue();
        } else {
          await onOpenPlayer?.call();
        }
    }
    await AppLogger.write('live-activity', '控制: $action');
  }

  /// 卡片上的爱心：收藏 / 取消收藏当前曲目。
  ///
  /// 构造方式与播放页顶部的收藏按钮（top_chrome_row.dart）一致：
  /// 音源引用从当前队列项取，不用可能已带签名临时地址的 PlayerTrack.coverUrl。
  Future<void> _toggleFavorite() async {
    final state = _ref.read(playerControllerProvider);
    final track = state.track;
    if (track == null) return;
    final queue = state.queue;
    final index = state.queueIndex;
    final music = index >= 0 && index < queue.length
        ? queue[index].music
        : null;
    final favorite = FavoriteTrack(
      id: track.id,
      title: track.title,
      artist: track.artist,
      album: track.album,
      sourceLabel: track.sourceLabel,
      coverUrl: music?.meta.picUrl ?? track.coverUrl,
      localPath: track.localPath,
      music: music,
      addedAt: DateTime.now(),
    );
    await _ref.read(favoritesProvider.notifier).toggle(favorite);
  }

  // MARK: - 状态推送

  /// 曲目变化（可能是换歌，也可能是首次播放）。
  void publish(PlayerState state) {
    final track = state.track;
    if (track == null) {
      _end();
      return;
    }
    final changed = track.id != _activeTrackId;
    _activeTrackId = track.id;
    // ★ 锁屏/控制中心的播放卡片由 MPNowPlayingInfoCenter 驱动，与实时活动
    //   （灵动岛）是两套机制。卡片不该被「实时活动」开关挡住，所以先无条件写。
    unawaited(() async {
      // 先做一次「能不能成为 Now Playing App」的自检：会话类别、远程命令、
      // 主信息是否写进来了。正常情况下 audio_service 已经写好，这一步只读；
      // 它没写成功时由原生侧用同一份数据补一条，锁屏卡片不至于整片空白。
      await _ensureNowPlaying(force: changed);
      await _pushNowPlaying(force: changed);
      if (changed) {
        await AppLogger.logIosMediaSession('track-change');
      }
    }());
    if (!_liveActivityEnabled) {
      // 开关关着：只维护系统卡片，收掉可能残留的 App 自建活动。
      _endActivityOnly();
      return;
    }
    if (!_available) {
      // 可能只是「实时活动开关后来才打开」，重试一次而不是永远放弃。
      unawaited(_ensureAvailable());
      return;
    }
    final playback = _ref.read(playerAudioHandlerProvider).playbackState.value;
    if (!_shouldHoldActivity(playback)) {
      // 暂停状态下 PlayerState 的其它变化（例如持久化 checkpoint）不能把
      // 已经结束的灵动岛又建回来。
      _endActivityOnly();
      return;
    }
    unawaited(_push(afterArtwork: changed));
  }

  /// 当前播放状态是否应该保留 / 发起灵动岛活动。
  ///
  /// - 播放中、加载 / 缓冲 / 出错换源 / 播完待切歌：保留（活动不能闪断，
  ///   后台一旦结束就建不回来）；
  /// - 用户暂停（ready 且未播放）与停止（idle 且未播放）：不保留。
  ///   暂停后灵动岛应及时收起，由系统「正在播放」卡片接管播放控制 ——
  ///   系统卡片和音频会话都不动，所以按播放键仍回到本 App 继续。
  bool _shouldHoldActivity(PlaybackState playback) {
    if (playback.playing) return true;
    return switch (playback.processingState) {
      AudioProcessingState.loading ||
      AudioProcessingState.buffering ||
      AudioProcessingState.error ||
      AudioProcessingState.completed => true,
      _ => false,
    };
  }

  void _onPlaybackState(PlaybackState state) {
    final playerState = _ref.read(playerControllerProvider);
    if (playerState.track == null) {
      _end();
      return;
    }
    unawaited(_ensureNowPlaying());
    unawaited(_pushNowPlaying());
    if (!_liveActivityEnabled) {
      _endActivityOnly();
      return;
    }
    if (!_available) {
      unawaited(_ensureAvailable());
      return;
    }
    final processing = state.processingState;
    if (processing == AudioProcessingState.error) {
      // ★ 播放出错（切源 / 自动跳过）时**绝不能结束活动**：控制器马上会换源或
      //   切下一首重新加载，而 ActivityKit 只允许前台新建活动 —— 如果在后台
      //   （锁屏）把活动结束掉，新的就建不出来，灵动岛要等回到 App 才恢复。
      //   真正播不出来时 PlayerState 的 track 会被清空，由 publish 统一收尾。
      _cancelStopEnd();
      unawaited(_push(afterArtwork: false));
      return;
    }
    // 用户暂停：立刻结束灵动岛，不要再等 3 秒或等下一首歌。
    if (processing == AudioProcessingState.ready && !state.playing) {
      _endActivityOnly();
      return;
    }
    // 注意：completed 不停活动 —— 下一首马上会接着 start，
    // 停掉再建会让灵动岛闪一下（后台也建不出来）。
    if (processing == AudioProcessingState.idle && !state.playing) {
      // 停止态给一个短暂宽限期：音频引擎在切歌 / 重新加载时偶尔会短暂回 idle，
      // 立刻结束会误杀灵动岛。宽限期后仍是 idle 才真正结束。
      _scheduleStopEnd();
      return;
    }
    _cancelStopEnd();
    unawaited(_push(afterArtwork: false));
  }

  Timer? _stopEndTimer;

  /// idle 停止态延迟收尾；期间恢复播放 / 开始加载会取消。
  void _scheduleStopEnd() {
    _stopEndTimer?.cancel();
    _stopEndTimer = Timer(const Duration(seconds: 3), () {
      _stopEndTimer = null;
      final playerState = _ref.read(playerControllerProvider);
      if (playerState.track == null) return; // publish 会收尾
      final playback = _ref
          .read(playerAudioHandlerProvider)
          .playbackState
          .value;
      if (playback.processingState == AudioProcessingState.idle &&
          !playback.playing) {
        _end();
      }
    });
  }

  void _cancelStopEnd() {
    _stopEndTimer?.cancel();
    _stopEndTimer = null;
  }

  /// 计算要推给原生的载荷。
  ///
  /// 返回 null 表示这次没有实质变化（比如进度回调），可以跳过，
  /// 避免把通道刷爆。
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
    final loading =
        playback.processingState == AudioProcessingState.loading ||
        playback.processingState == AudioProcessingState.buffering;

    // audio_service 的 updatePosition 是「上次更新时的位置」，
    // 播放中要按经过时间补上，否则进度条会一直落后。
    var positionMs = playback.updatePosition.inMilliseconds;
    if (playing) {
      final elapsed = DateTime.now()
          .difference(playback.updateTime)
          .inMilliseconds;
      if (elapsed > 0) positionMs += elapsed;
    }
    // 时长在 MediaItem 上，不在 PlaybackState 上；而且往往播放开始后才解析出来，
    // 所以这里每次都重新读，解析到之后会通过 durationStream 再推一次更新。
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
      'loading': loading,
      // 系统卡片上的「N / M」与队列跳转靠这两个字段。
      'queueIndex': state.queue.isEmpty
          ? 0
          : state.queueIndex.clamp(0, state.queue.length - 1).toInt(),
      'queueCount': state.queue.length,
      // 卡片上的爱心与播放模式按钮（Swift 侧映射图标）。
      'favorite': _ref.read(favoriteIdsProvider).contains(track.id),
      'playbackMode': state.playbackMode.name,
    };
  }

  /// 推送序号。连续换歌时多次 [_push] 会并行等待封面落盘，
  /// 只让最后发起的那次真正发给原生；否则先开始、后完成的旧推送
  /// 会把灵动岛覆盖回上一首（锁屏播放卡片不受影响，仍然是对的）。
  int _pushSerial = 0;

  Future<void> _push({required bool afterArtwork}) async {
    if (!_available || !_liveActivityEnabled) return;
    final track = _ref.read(playerControllerProvider).track;
    if (track == null) return;
    final playback = _ref.read(playerAudioHandlerProvider).playbackState.value;
    if (!_shouldHoldActivity(playback)) {
      _endActivityOnly();
      return;
    }
    final payload = _payload();
    if (payload == null) return;

    // 只有「换歌 / 播放状态变化 / 明显跳转」才值得推一次更新。
    // 位置量化到 5 秒，避免连续微调把通道刷爆；seek 会直接改变量化后的值。
    final signature = [
      payload['trackId'],
      payload['playing'],
      (payload['positionMs'] as int) ~/ 5000,
      payload['durationMs'],
      payload['favorite'],
      payload['playbackMode'],
    ].join('|');
    // 首帧（换歌）必须推一次，哪怕签名"看起来"没变。
    if (!afterArtwork && _activeStarted && signature == _lastSignature) return;

    final serial = ++_pushSerial;
    final cover = await _coverPayload(track);
    // 等待封面期间又来了更新的推送（或活动被结束）：这次作废。
    if (serial != _pushSerial || !_available) return;
    _lastSignature = signature;

    try {
      final method = _activeStarted ? 'update' : 'start';
      final applied = await _channel.invokeMethod<dynamic>(method, {
        ...payload,
        ...cover,
      });
      // 请求期间被暂停 / 切歌（_pushSerial 已变）：这次结果作废，别把标志改回去。
      if (serial != _pushSerial) return;
      _activeStarted = applied != false;
      if (!_activeStarted) _lastSignature = null;
    } on MissingPluginException {
      _available = false;
    } catch (error) {
      // 发送失败不能把签名卡死：下一次播放状态变化要能重新发起 / 更新。
      _lastSignature = null;
      _activeStarted = false;
      await AppLogger.write('live-activity', '推送失败: $error');
    }
  }

  bool _activeStarted = false;

  // MARK: - 锁屏 / 控制中心的队列位置

  String? _nowPlayingSignature;

  /// 上一次「Now Playing 资格自检」的时间，用来把通道调用节流到 3 秒一次。
  DateTime? _nowPlayingCheckedAt;
  String? _nowPlayingReportSignature;

  /// 系统播放（锁屏 / 控制中心）的资格自检。
  ///
  /// 苹果的三条硬性前提（见 ios/Runner/CyShineNowPlaying.swift 头部）：
  /// 非混音的音频会话、至少一条远程命令、`MPNowPlayingInfoCenter` 里有主信息。
  /// 这两条主要靠 audio_service（单一写入方）；这里只做它做不到的两件事：
  /// 听说会话被改坏了就校正回来，以及它一个字都没写进来时补一条。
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
            '锁屏 / 控制中心不显示卡片。这是系统行为，关掉该开关即可',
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
      '远程命令 0 项：audio_service 还没接管播放，系统不会给锁屏 / 控制中心卡片',
    );
  }

  /// 只补 `MPNowPlayingInfoCenter` 里 audio_service 不写的两个队列字段。
  ///
  /// 卡片本身（标题 / 歌手 / 专辑 / 时长 / 封面 / 进度 / 播放态）全部由
  /// audio_service 通过同一个 center 写入 —— 这是 Apple 规范
  /// （Becoming a now playable app）要求的**单一写入方**。以前这里也整条写一份，
  /// 两边互相覆盖：它的字典没有队列号，我们的字典没有专辑，锁屏字段会来回闪，
  /// 而且它一旦先接管远程命令，我们还会把「拖动进度」关掉。
  ///
  /// 现在只发队列位置，原生侧做「读—改—写」，换歌或队列变化时才发一次。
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

  Future<Map<String, dynamic>> _coverPayload(PlayerTrack? track) async {
    try {
      final embedded = await _ref
          .read(playerAudioHandlerProvider)
          .cacheArtwork(track?.coverBytes);
      final cover =
          embedded?.toString() ??
          CoverImageSource.normalizeUrl(track?.coverUrl, size: 512) ??
          '';
      return {
        'cover': cover,
        'headers': CoverImageSource.headersFor(cover) ?? {},
      };
    } catch (error) {
      await AppLogger.write('live-activity', '封面处理失败: $error');
      return {'cover': '', 'headers': <String, String>{}};
    }
  }

  /// 只结束灵动岛的实时活动。
  ///
  /// **不碰**锁屏 / 控制中心的系统播放卡片（MPNowPlayingInfoCenter 与音频会话）：
  /// 那张卡片归 audio_service 管，暂停时继续保留，系统才会把本 App 记成
  /// 「上次使用的播放 App」，锁屏 / 耳机按播放键仍回到这里继续，而不是拉起别的音乐 App。
  void _endActivityOnly({bool force = false, bool forgetTrack = false}) {
    if (!force && !_activeStarted && _lastSignature == null) return;
    final hadStarted = _activeStarted;
    _pushSerial++;
    _activeStarted = false;
    if (forgetTrack) _activeTrackId = null;
    _lastSignature = null;
    _cancelStopEnd();
    // ★ 不管灵动岛有没有起来都要通知原生：原生会顺带结束实时活动。
    unawaited(
      _channel.invokeMethod<void>('end').catchError((Object error) async {
        if (hadStarted) {
          await AppLogger.write('live-activity', '结束活动失败: $error');
        }
      }),
    );
  }

  void _end() {
    _endActivityOnly(force: true, forgetTrack: true);
    // 锁屏卡片的去重签名也要清掉，否则下次播放同一首歌时会因为
    // 「签名没变」而不再写 nowPlayingInfo，卡片就停在停止态。
    _nowPlayingSignature = null;
    _nowPlayingCheckedAt = null;
    _nowPlayingReportSignature = null;
  }

  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _end();
    unawaited(_playbackSubscription?.cancel());
    _playbackSubscription = null;
    unawaited(_durationSubscription?.cancel());
    _durationSubscription = null;
  }
}
