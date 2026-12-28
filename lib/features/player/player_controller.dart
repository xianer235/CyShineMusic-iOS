import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart'
    show AudioServiceRepeatMode, AudioServiceShuffleMode, MediaItem;
import 'package:bass_player/bass_player.dart'
    show BassPlaybackSnapshot, BassProcessingState, BassPlayerException;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/music_api.dart';
import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_config.dart';
import '../../core/gateway/gateway_cover.dart';
import '../../core/gateway/track_probe.dart';
import '../../core/gateway/track_probe_controller.dart';
import '../../core/models/enums.dart';
import '../../core/models/lyric_info.dart';
import '../../core/models/music_info.dart';
import '../../core/music_sources/music_url_resolver.dart';
import '../../core/services/app_logger.dart';
import '../../core/services/tagger.dart';
import '../../core/storage/failed_track_store.dart';
import '../../core/storage/playback_history_store.dart';
import '../../core/storage/settings_store.dart';
import '../../core/ui/cover_image_source.dart';
import '../downloads/download_history_store.dart';
import '../equalizer/equalizer_store.dart';
import '../gateway/gateway_media.dart';
import '../offline/offline_store.dart';
import 'bluetooth_lyric_metadata.dart';
import 'lyric_parser.dart';
import 'player_audio_handler.dart';
import 'player_models.dart';
import 'player_session_snapshot.dart';
import 'player_session_store.dart';
import 'queue_item.dart';

export 'player_models.dart';

PlayerProcessingState _mapProcessingState(BassProcessingState value) =>
    switch (value) {
      BassProcessingState.idle => PlayerProcessingState.idle,
      BassProcessingState.loading => PlayerProcessingState.loading,
      BassProcessingState.buffering => PlayerProcessingState.buffering,
      BassProcessingState.ready => PlayerProcessingState.ready,
      BassProcessingState.completed => PlayerProcessingState.completed,
      BassProcessingState.error => PlayerProcessingState.idle,
    };

const _lyricLoadTimeout = Duration(seconds: 8);
const _embeddedTagReadTimeout = Duration(seconds: 8);
const _positionCheckpointInterval = Duration(seconds: 2);
const _stalledPlaybackRecoveryDelay = Duration(seconds: 12);
const _stallProgressResetThreshold = Duration(seconds: 1);

/// 主流播放器的「上一首」都是分段的：听了一段就只是回到开头。
const _previousRestartPosition = Duration(seconds: 3);

/// 连续失败上限。队列里如果有一大片坏项（文件被删、音源全挂），
/// 逐个跳下去会把整队刷完并且疯狂打网络请求，所以到顶就停手。
const _maxConsecutiveLoadFailures = 3;

/// 「队列还能往下续」时用的取数回调。
///
/// 歌单 / 榜单是按页拉的（网关一页 100 首），而「播放全部」只能把**已经加载
/// 的那一页**变成队列 —— 播到第 100 首就没有下一首了，看起来就像「播完最后
/// 一首再也不往下走」。页面把这个闭包交给队列，队列在快见底时自己补页，
/// 于是退出页面、路由销毁之后也照样能续上。
///
/// 约定：返回空列表 = 上游没有更多了；抛异常 = 这次没取到，下次还能再试。
typedef QueueContinuation = Future<List<QueueItem>> Function();

final playbackStallRecoveryDelayProvider = Provider<Duration>(
  (_) => _stalledPlaybackRecoveryDelay,
);

/// 远端流还没下载到目标位置时，BASS 用 [BASS_ERROR_POSITION] 拒掉定位。
/// 不把这次跳转丢掉：界面先停在目标位置，按这个间隔重试，缓冲追上就落位。
const _bufferedSeekRetryInterval = Duration(milliseconds: 150);
const _bufferedSeekTimeout = Duration(seconds: 15);
const _bassErrorPosition = 7;

final bufferedSeekRetryIntervalProvider = Provider<Duration>(
  (_) => _bufferedSeekRetryInterval,
);
final bufferedSeekTimeoutProvider = Provider<Duration>(
  (_) => _bufferedSeekTimeout,
);

class PlayerController extends StateNotifier<PlayerState>
    with WidgetsBindingObserver {
  PlayerController(this._ref)
    : _audioHandler = _ref.read(playerAudioHandlerProvider),
      _sessionStore = PlayerSessionStore(_ref.read(sharedPreferencesProvider)),
      _stallRecoveryDelay = _ref.read(playbackStallRecoveryDelayProvider),
      _bufferedSeekRetryInterval = _ref.read(bufferedSeekRetryIntervalProvider),
      _bufferedSeekTimeout = _ref.read(bufferedSeekTimeoutProvider),
      super(const PlayerState()) {
    _audioHandler.bindTransportCallbacks(
      owner: this,
      onPrevious: playPrevious,
      onNext: playNext,
      onQueueItem: playQueueItem,
      onRepeatMode: _handleSystemRepeatMode,
      onShuffleMode: _handleSystemShuffleMode,
    );
    _subscriptions = [
      _audioHandler.positionStream.listen((position) {
        if (!mounted || _transportSuppressionToken != null) return;
        // 远端流的定位还在等缓冲时，进度条/歌词要停在用户点的目标位置，
        // 否则会被仍在播放的旧位置每 200ms 拉回去，看起来就像跳转被吞了。
        if (_bufferedSeekTarget == null) {
          state = state.copyWith(position: position);
        }
        // 3 秒规则下"上一首"在播过 3 秒后就变成可点（回本曲开头），
        // 但可用性原本只在切歌 / 暂停 / 换模式时才算，第一首会一直显示灰色。
        // 这里只在布尔值真的翻转时才补一次状态，避免每 200ms 都通知 UI。
        final canPlayPrevious = _canPlayPrevious;
        if (canPlayPrevious != state.canPlayPrevious) {
          state = state.copyWith(canPlayPrevious: canPlayPrevious);
        }
        _recordPlaybackProgress(position);
        _syncBluetoothMetadata();
        _schedulePositionCheckpoint();
      }),
      _audioHandler.durationStream.listen((duration) {
        if (!mounted || _transportSuppressionToken != null) return;
        state = state.copyWith(duration: duration ?? Duration.zero);
        _schedulePositionCheckpoint();
      }),
      _audioHandler.playerStateStream.listen((playerState) {
        if (!mounted || _transportSuppressionToken != null) return;
        final wasPlaying = state.playing;
        if (!wasPlaying &&
            playerState.playing &&
            playerState.processingState != BassProcessingState.completed) {
          _completionHandledForTrackId = null;
          _pausedBySleepTimer = false;
        }
        state = state.copyWith(
          playing: playerState.playing,
          processingState: _mapProcessingState(playerState.processingState),
        );
        _syncBluetoothMetadata();
        if ((wasPlaying && !playerState.playing) ||
            playerState.processingState == BassProcessingState.completed) {
          _persistPositionCheckpoint();
        }
        if (playerState.processingState == BassProcessingState.completed) {
          _autoAdvanceAfterCompletion();
        }
        _logPlaybackState(playerState);
        _updateStallRecovery(playerState);
      }),
      _audioHandler.errorStream.listen(_handlePlaybackError),
    ];
    _ref.listen<AppSettings>(settingsProvider, (previous, next) {
      if (previous?.allowMixWithOthers != next.allowMixWithOthers) {
        unawaited(_applyAudioMixingPreference(next.allowMixWithOthers));
      }
      if (previous?.bluetoothLyricEnabled != next.bluetoothLyricEnabled ||
          previous?.bluetoothFullLyricEnabled !=
              next.bluetoothFullLyricEnabled) {
        _syncBluetoothMetadata(force: true);
      }
    });
    _ref.listen<EqualizerSettings>(equalizerProvider, (_, next) {
      _scheduleEqualizerApply(next);
    }, fireImmediately: true);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refreshBlockedTracks());

    // 列表页探测出「确实没音源」后立刻并入跳过集合：顺序播放/自动续播
    // 不用再在坏歌上各等一次 1~4 秒的超时。
    _ref.listen<Map<String, TrackProbeResult>>(trackProbeProvider, (_, next) {
      _applyProbedUnplayable(next);
    });

    final restored = _sessionStore.read();
    if (restored == null) {
      _publishPlaybackMode();
    } else {
      final autoPlay = _ref.read(settingsProvider).autoPlayOnStartup;
      unawaited(
        AppLogger.write(
          'player',
          'restore_session start track=${restored.track.id} '
              'local=${restored.track.isLocal} queue=${restored.queue.length} '
              'queueIndex=${restored.queueIndex} autoPlay=$autoPlay',
        ),
      );
      _pendingRestoredSession = restored;
      _hydrateRestoredSession(restored);
      _sessionRestoreFuture = _restorePersistedSession(
        restored,
        autoPlay: autoPlay,
      );
      unawaited(_sessionRestoreFuture);
    }
  }

  Future<void> _applyAudioMixingPreference(bool value) async {
    try {
      await _audioHandler.setAllowMixWithOthers(value);
    } catch (error) {
      await AppLogger.write(
        'player',
        'apply shared playback setting failed: $error',
      );
    }
  }

  /// 启动时读一次失败黑名单。
  ///
  /// 读失败就当空集合：跳过坏曲目只是体验优化，不能因为它挡住播放。
  Future<void> _refreshBlockedTracks() async {
    try {
      _blockedTrackIds = await _ref.read(failedTrackStoreProvider).blockedIds();
    } catch (error) {
      unawaited(
        AppLogger.write('player', 'load failed-track list failed: $error'),
      );
    }
  }

  /// 把「刚刚真正开始播放的这首」写进本地历史。
  ///
  /// 只在加载成功后调用：解析音源失败、被换源取消的尝试不算听过。
  /// 恢复上次会话时会重新走一遍加载流程，但那不是一次「用户听了这首歌」，
  /// 所以恢复路径调用加载方法时传 `recordHistory: false`。
  void _recordPlaybackHistory() {
    if (!mounted) return;
    final track = state.track;
    if (track == null) return;
    final entry = PlaybackHistoryEntry(
      id: track.id,
      title: track.title,
      artist: track.artist,
      album: track.album,
      sourceLabel: track.sourceLabel,
      coverUrl: track.coverUrl,
      localPath: track.localPath,
      music: _currentMusic,
      playedAt: DateTime.now(),
    );
    unawaited(_writePlaybackHistory(entry));
  }

  Future<void> _writePlaybackHistory(PlaybackHistoryEntry entry) async {
    try {
      await _ref.read(playbackHistoryProvider.notifier).record(entry);
    } catch (error) {
      unawaited(
        AppLogger.write('player', 'record playback history failed: $error'),
      );
    }
  }

  /// 记一次播放失败，供后续自动续播跳过。
  void _rememberFailedTrack() {
    if (!_hasCurrentQueueTrack) return;
    final item = _queue[_queueIndex];
    _blockedTrackIds = {..._blockedTrackIds, item.id};
    unawaited(_persistFailedTrack(item.id, state.error));
  }

  /// 把探测确认「没音源」的曲目并入跳过集合。
  ///
  /// 只影响「下一首」和自动续播：用户手动点这类歌仍会尝试播放一次。
  /// 探测结论在网关只缓存 6 小时，把它当永久封禁会让用户永远点不进去。
  void _applyProbedUnplayable(Map<String, TrackProbeResult> results) {
    if (results.isEmpty) return;
    final incoming = <String>[
      for (final entry in results.entries)
        if (entry.value.isDead) entry.key,
    ];
    if (incoming.isEmpty) return;

    final next = {..._blockedTrackIds, ...incoming};
    if (next.length == _blockedTrackIds.length) return;
    _blockedTrackIds = next;

    unawaited(_persistProbedFailures(incoming));
    // 队列可用性要跟着变：跳过后「下一首」按钮该亮就亮。
    _syncQueueAvailability();
  }

  /// 探测结论落盘，重启后不用重探就能跳过。
  ///
  /// 和播放失败共用一份名单（24 小时），理由一致：都代表「最近确认播不出来」。
  Future<void> _persistProbedFailures(Iterable<String> ids) async {
    try {
      await _ref
          .read(failedTrackStoreProvider)
          .markAllFailed(ids, reason: 'probe');
    } catch (error) {
      unawaited(
        AppLogger.write('player', 'persist probed failures error: $error'),
      );
    }
  }

  Future<void> _persistFailedTrack(String id, String? reason) async {
    try {
      await _ref.read(failedTrackStoreProvider).markFailed(id, reason: reason);
    } catch (error) {
      unawaited(AppLogger.write('player', 'mark failed track error: $error'));
    }
  }

  final Ref _ref;
  final PlayerAudioHandler _audioHandler;
  final PlayerSessionStore _sessionStore;
  final Duration _stallRecoveryDelay;
  final Duration _bufferedSeekRetryInterval;
  final Duration _bufferedSeekTimeout;
  late final List<StreamSubscription<Object?>> _subscriptions;
  Timer? _positionCheckpointTimer;
  Timer? _stallRecoveryTimer;
  Future<void> _persistChain = Future<void>.value();
  Object? _requestToken;
  Object? _transportSuppressionToken;

  /// 队列切歌意图的序号，每次 [_playQueueIndex] 自增。
  ///
  /// 加载期间允许继续切歌后，可能有多个加载同时停在各自的 `await` 上：
  /// 只有序号最新的那个才能改动队列失败计数，也不能因为旧请求被取消就
  /// 把新选中的那首当成“坏项”顺延掉。
  int _transitionSerial = 0;

  /// 用户在加载/切源期间拖过的进度条目标，流就绪后补执行。
  Duration? _pendingSeekPosition;

  /// 远端流暂时没缓冲到目标位置时的待跳转目标（见 [_armBufferedSeek]）。
  Timer? _bufferedSeekRetryTimer;
  Duration? _bufferedSeekTarget;
  Stopwatch? _bufferedSeekStopwatch;
  int _bufferedSeekAttempts = 0;
  int _bufferedSeekGeneration = 0;
  bool _bufferedSeekInFlight = false;
  PlayerSessionSnapshot? _pendingRestoredSession;
  Future<void>? _sessionRestoreFuture;
  MusicInfo? _currentMusic;
  Quality? _currentQuality;

  /// 24 小时内确认播不出来的曲目 id。
  ///
  /// 判断「下一首」必须是同步的（它要被锁屏回调、自动续播、UI 直接调用），
  /// 所以启动时把黑名单一次性读进内存，之后只往里加，不回读磁盘。
  Set<String> _blockedTrackIds = <String>{};
  List<QueueItem> _queue = const [];
  int _queueIndex = -1;
  List<int> _playOrder = const [];
  int _playOrderCursor = -1;
  String? _queueOrigin;

  /// 队列尾部「还能再取一页」时的回调。见 [playQueue] 的 continuation 参数。
  QueueContinuation? _queueContinuation;

  /// 上一次补页还没回来。补页必须串行，否则同一次翻页会被追加两遍。
  bool _extendingQueue = false;

  /// 上游已经明确「没有更多了」（取回来的页是空的）。
  bool _queueDrained = false;
  int _consecutiveLoadFailures = 0;
  final math.Random _random = math.Random();
  String? _completionHandledForTrackId;
  Set<String> _attemptedRemoteSourceIds = <String>{};
  bool _lateSourceFallbackActive = false;
  int _sleepTimerPauseGeneration = 0;
  bool _pausedBySleepTimer = false;
  int _softStallRecoveryAttempts = 0;
  Duration _stallProgressAnchor = Duration.zero;
  BassProcessingState? _lastLoggedProcessingState;
  bool? _lastLoggedPlaying;
  Stopwatch? _bufferingStopwatch;
  final BluetoothLyricMetadataCoordinator _bluetoothLyricMetadata =
      BluetoothLyricMetadataCoordinator();

  MusicInfo? get currentMusic => _currentMusic;

  /// 队列来源描述（如 `NAS · 专辑名`）。只用于展示，不参与播放决策。
  String? get queueOrigin => _queueOrigin;

  /// Widget cold-start commands must wait until the saved audio source is
  /// ready; loading it still follows the existing startup/autoplay setting.
  Future<void> waitForSessionRestore() async {
    await _sessionRestoreFuture;
  }

  /// 统一播放入口：把「用户点击时所在的整个列表」变成播放队列。
  ///
  /// 队列是唯一数据源，上一首 / 下一首 / 自动续播全部基于 [_queue] 与
  /// [_playOrder] 推导，页面退出、路由销毁都不会再让续播断掉。
  ///
  /// 不可播放的项会被剔除（用户点的那首刚好不可播时顺延到后面的项），
  /// 因此 [startIndex] 需要在过滤后的列表上重新定位。
  Future<void> playQueue(
    List<QueueItem> items, {
    int startIndex = 0,
    String? origin,
    QueueContinuation? continuation,
  }) async {
    _pendingRestoredSession = null;
    final playable = <QueueItem>[];
    var mappedIndex = -1;
    var startFilteredOut = false;
    for (var index = 0; index < items.length; index++) {
      final item = items[index];
      if (!item.isPlayable) {
        // 被点的那首本身不可播时，顺延到它后面第一个可播项。
        if (index == startIndex) startFilteredOut = true;
        continue;
      }
      // 已确认播不出来的曲目（探测结论或 24 小时内的失败记录）不进队列：
      // 用户点「播放全部」时，不该先在一首注定失败的歌上卡一下。
      // 被点的那一首例外——用户明确点了它，就给他一次机会。
      if (index != startIndex && _blockedTrackIds.contains(item.id)) {
        continue;
      }
      if (index == startIndex) mappedIndex = playable.length;
      if (startFilteredOut && mappedIndex < 0) mappedIndex = playable.length;
      playable.add(item);
    }
    _queueOrigin = origin;
    // 换整队列 = 旧的续页游标作废。哪怕这次没传 continuation（例如本地歌单
    // 已经全量在手），也必须清掉，否则会把上一张歌单的下一页接到新队列上。
    _queueContinuation = continuation;
    _extendingQueue = false;
    _queueDrained = false;

    if (playable.isEmpty) {
      _queue = const [];
      _queueIndex = -1;
      _playOrder = const [];
      _playOrderCursor = -1;
      _consecutiveLoadFailures = 0;
      _queueContinuation = null;
      _queueDrained = true;
      state = state.copyWith(error: '没有可播放的歌曲');
      _syncQueueAvailability();
      return;
    }

    // startIndex 越界、或它后面已经没有可播项时，退到首项而不是让队列空转。
    if (mappedIndex < 0) mappedIndex = 0;
    _queue = List<QueueItem>.unmodifiable(playable);
    _queueIndex = mappedIndex;
    _consecutiveLoadFailures = 0;
    _rebuildPlayOrder(anchorIndex: _queueIndex);
    _syncQueueAvailability();
    _persistFullSession();
    await _playQueueIndex(_queueIndex);
  }

  @Deprecated('改用 playQueue，队列项已是 QueueItem')
  Future<void> playFromMusic(MusicInfo music, {Quality? quality}) async {
    final item = QueueItem.fromMusic(music, quality: quality);
    if (item == null) {
      state = state.copyWith(error: '歌曲信息不完整，无法播放');
      return;
    }
    await playQueue([item], origin: music.source.label);
  }

  Future<bool> _playRemoteMusic(
    MusicInfo music, {
    Quality? quality,
    bool autoPlay = true,
    Duration initialPosition = Duration.zero,
    PlayerTrack? restoredTrack,
    bool showErrors = true,
    bool preservePresentation = false,
    Set<String> excludedSourceIds = const <String>{},
    bool recordHistory = true,
  }) async {
    _completionHandledForTrackId = null;
    _pausedBySleepTimer = false;
    final pauseGeneration = _sleepTimerPauseGeneration;
    final token = Object();
    _requestToken = token;
    _transportSuppressionToken = token;
    // 换曲时清掉上一首残留的"待跳转目标"，否则会把位置带到新曲目上。
    _pendingSeekPosition = null;
    _cancelBufferedSeek();
    final selectedQuality =
        quality ??
        music.playbackQualityFor(
          _ref.read(settingsProvider).onlinePlaybackQuality,
        );
    _currentMusic = music;
    _logPlayback(
      'load_start kind=remote music=${music.source.code}:${music.id} '
      'requestedQuality=${selectedQuality.code} '
      'initialPositionMs=${initialPosition.inMilliseconds} '
      'autoPlay=$autoPlay excludedSources=${excludedSourceIds.length}',
    );
    if (excludedSourceIds.isEmpty) {
      _attemptedRemoteSourceIds = <String>{};
    }
    // 封面优先用无头也能取的签名地址：播放页和锁屏卡片都带不了令牌。
    final artworkUrl = _preferredArtworkUrl(music) ?? restoredTrack?.coverUrl;
    final transitionTrack = PlayerTrack.fromMusic(
      music: music,
      quality: selectedQuality,
      url: '',
      coverUrl: artworkUrl,
    );
    if (preservePresentation) {
      state = state.copyWith(
        track: restoredTrack ?? state.track,
        loading: true,
        playing: false,
        processingState: PlayerProcessingState.loading,
        canPlayPrevious: _canPlayPrevious,
        canPlayNext: _canPlayNext,
        queue: List<QueueItem>.unmodifiable(_queue),
        queueIndex: _queueIndex,
        error: null,
      );
    } else {
      // ★ 加载期间也要保留一个可展示的曲目（名字/歌手/封面来自队列项），
      //   不能把 track 置空：锁屏卡片与灵动岛都会在这段时间失去内容；
      //   更糟的是实时活动会把“track 为空”当成停止并结束活动。
      state = state.beginTrackLoading(
        nextTrack: restoredTrack ?? transitionTrack,
        canPlayPrevious: _canPlayPrevious,
        canPlayNext: _canPlayNext,
        queue: List<QueueItem>.unmodifiable(_queue),
        queueIndex: _queueIndex,
      );
    }

    await _beginAudioTransition(
      token,
      _buildMediaItem(
        transitionTrack,
        artUri: _networkArtworkUri(transitionTrack.coverUrl),
      ),
    );
    if (!identical(_requestToken, token)) return false;

    // Lyrics only depend on `music`, not on URL resolution/audio setup/cover.
    // Start them after the old transport is stopped so no old playback state
    // can leak back into the new track's loading screen.
    // A quality switch invalidates the previous request token. If lyrics were
    // still loading, restart that request so the preserved spinner can finish.
    if (!preservePresentation || state.lyricLoading) {
      unawaited(_loadLyricsForMusic(music, token, logPrefix: 'lyric load'));
    }

    try {
      final api = _ref.read(musicApiProvider);
      Future<String?> fetchCover() async {
        if (artworkUrl != null) return artworkUrl;
        try {
          return await api.getPicUrl(musicInfo: music) ??
              restoredTrack?.coverUrl;
        } catch (_) {
          return restoredTrack?.coverUrl;
        }
      }

      final coverFuture = fetchCover();

      final fallback = await _ref
          .read(musicUrlResolverProvider)
          .useFirstAvailable(
            music: music,
            quality: selectedQuality,
            excludedSourceIds: excludedSourceIds,
            isCancelled: () => !identical(_requestToken, token),
            use: (_, resolved) async {
              if (resolved.url.trim().isEmpty) {
                throw Exception('音源没有返回播放地址');
              }
              final resolvedQuality = resolved.type ?? selectedQuality;
              final initialTrack = PlayerTrack.fromMusic(
                music: music,
                quality: resolvedQuality,
                url: resolved.url,
                coverUrl: music.meta.picUrl,
              );
              // ★ 不要在这里等封面落盘。
              // audio_service 收到 setMediaItem 就同步写 nowPlayingInfo；
              // 如果先 await 封面下载，网络慢时锁屏 / 控制中心的卡片要等几秒
              // 才出现（甚至一直不出现）。先推主信息，封面在下面
              // _publishMediaMetadata 里补。
              final initialItem = _buildMediaItem(
                initialTrack,
                artUri: _networkArtworkUri(initialTrack.coverUrl),
              );
              if (!identical(_requestToken, token)) {
                throw const MusicSourceFallbackCancelledException();
              }
              await _audioHandler.load(
                item: initialItem,
                sourceUri: Uri.parse(resolved.url),
                queueIndex: _hasCurrentQueueTrack ? _queueIndex : null,
              );
              return resolved;
            },
          );
      if (!identical(_requestToken, token)) return false;
      final resolved = fallback.value;
      final resolvedQuality = resolved.type ?? selectedQuality;
      _currentQuality = resolvedQuality;
      _attemptedRemoteSourceIds = {
        if (resolvedQuality == selectedQuality) ...excludedSourceIds,
        ...fallback.attemptedSourceIds,
      };
      final coverUrl = await coverFuture;
      if (!identical(_requestToken, token)) return false;

      final sourceQualities = fallback.source.qualitiesFor(music.source);
      final track = PlayerTrack.fromMusic(
        music: music,
        quality: resolvedQuality,
        url: resolved.url,
        coverUrl: coverUrl,
        availableQualities: sourceQualities.isEmpty
            ? music.sortedQualities.map((item) => item.type)
            : sourceQualities,
      );
      final finalItem = await _mediaItemForTrack(
        track,
        duration: _audioHandler.duration,
      );
      if (!identical(_requestToken, token)) return false;
      _endTransportSuppression(token);
      final bufferedSeekTarget = await _seekAfterRestore(
        initialPosition,
        token,
      );
      if (!identical(_requestToken, token)) return false;
      state = state.copyWith(
        track: track,
        loading: false,
        playing: _audioHandler.playing,
        position: bufferedSeekTarget ?? _audioHandler.position,
        duration: _audioHandler.duration ?? Duration.zero,
        processingState: _mapProcessingState(_audioHandler.processingState),
        error: null,
      );
      if (bufferedSeekTarget != null) {
        _armBufferedSeek(bufferedSeekTarget, token: token);
      }
      _logPlayback(
        'load_ready kind=remote music=${music.source.code}:${music.id} '
        'resolverSource=${fallback.source.id} quality=${resolvedQuality.code} '
        'attemptedSources=${fallback.attemptedSourceIds.join(',')} '
        'positionMs=${state.position.inMilliseconds} '
        'durationMs=${state.duration.inMilliseconds}',
      );
      _publishMediaMetadata(finalItem);
      _syncQueueAvailability();
      if (recordHistory) _recordPlaybackHistory();
      _persistFullSession();
      if (!identical(_requestToken, token)) return false;
      if (autoPlay && pauseGeneration == _sleepTimerPauseGeneration) {
        await _audioHandler.play();
        if (!identical(_requestToken, token)) return false;
      }
      return true;
    } on MusicSourceFallbackCancelledException {
      return false;
    } catch (e) {
      if (e is MusicSourceFallbackException) {
        _attemptedRemoteSourceIds.addAll(
          e.failures.map((failure) => failure.source.id),
        );
      }
      await AppLogger.write('player', 'play remote failed: $e');
      if (!identical(_requestToken, token)) return false;
      _audioHandler.failTrackTransition(e);
      _endTransportSuppression(token);
      _pendingSeekPosition = null;
      _cancelBufferedSeek();
      state = state.copyWith(
        // 没播起来就不该留着加载期用来占位的曲目（切品质失败保留原曲目）。
        track: preservePresentation ? state.track : null,
        loading: false,
        lyricLoading: preservePresentation ? state.lyricLoading : false,
        playing: false,
        processingState: PlayerProcessingState.idle,
        error: showErrors ? describeDioError(e) : null,
      );
      return false;
    }
  }

  Future<bool> switchQuality(Quality quality) async {
    final music = _currentMusic;
    final track = state.track;
    if (music == null || track == null || track.isLocal || state.loading) {
      return false;
    }
    final current = _currentQuality ?? Quality.tryFromCode(track.qualityLabel);
    if (current == quality) return true;
    final available = track.availableQualities;
    if (available.isNotEmpty && !available.contains(quality)) return false;

    return _playRemoteMusic(
      music,
      quality: quality,
      autoPlay: state.playing,
      initialPosition: state.position,
      restoredTrack: track,
      preservePresentation: true,
    );
  }

  void _handlePlaybackError(Object error) {
    if (!mounted || _pausedBySleepTimer) return;
    if (_transportSuppressionToken != null ||
        _lateSourceFallbackActive ||
        state.loading) {
      // The active load pipeline owns this failure and reports it through its
      // own catch. Log it anyway so a stall that never reaches that catch is
      // not completely invisible.
      unawaited(
        AppLogger.write(
          'player',
          'playback error while loading (handled by load path): $error',
        ),
      );
      return;
    }
    final music = _currentMusic;
    final track = state.track;
    if (music == null || track == null || track.isLocal) return;

    final quality = _currentQuality;
    final position = state.position;
    final excluded = Set<String>.of(_attemptedRemoteSourceIds);
    final pauseGeneration = _sleepTimerPauseGeneration;
    _lateSourceFallbackActive = true;
    unawaited(() async {
      await AppLogger.write(
        'player',
        'active source playback failed, trying fallback: $error',
      );
      try {
        if (!mounted || pauseGeneration != _sleepTimerPauseGeneration) return;
        await _playRemoteMusic(
          music,
          quality: quality,
          initialPosition: position,
          restoredTrack: track,
          excludedSourceIds: excluded,
        );
      } finally {
        _lateSourceFallbackActive = false;
      }
    }());
  }

  void _updateStallRecovery(BassPlaybackSnapshot playerState) {
    final track = state.track;
    final stalled =
        !state.loading &&
        track != null &&
        !track.isLocal &&
        playerState.playing &&
        playerState.processingState == BassProcessingState.buffering;
    if (!stalled) {
      _cancelStallRecoveryTimer();
      return;
    }
    if (_stallRecoveryTimer?.isActive ?? false) return;

    final trackId = track.id;
    final requestToken = _requestToken;
    _stallRecoveryTimer = Timer(_stallRecoveryDelay, () {
      _stallRecoveryTimer = null;
      if (!mounted ||
          state.loading ||
          state.track?.id != trackId ||
          !identical(_requestToken, requestToken) ||
          !_audioHandler.playing ||
          _audioHandler.processingState != BassProcessingState.buffering) {
        return;
      }
      unawaited(_recoverStalledPlayback(trackId, requestToken));
    });
  }

  void _logPlaybackState(BassPlaybackSnapshot playerState) {
    final previousState = _lastLoggedProcessingState;
    final previousPlaying = _lastLoggedPlaying;
    if (previousState == playerState.processingState &&
        previousPlaying == playerState.playing) {
      return;
    }
    _lastLoggedProcessingState = playerState.processingState;
    _lastLoggedPlaying = playerState.playing;

    if (playerState.processingState == BassProcessingState.buffering &&
        previousState != BassProcessingState.buffering) {
      _bufferingStopwatch = Stopwatch()..start();
      _logPlayback('buffering_start ${_playbackLogContext(playerState)}');
      return;
    }

    if (previousState == BassProcessingState.buffering) {
      final stopwatch = _bufferingStopwatch;
      stopwatch?.stop();
      _bufferingStopwatch = null;
      _logPlayback(
        'buffering_end elapsedMs=${stopwatch?.elapsedMilliseconds ?? -1} '
        '${_playbackLogContext(playerState)}',
      );
      return;
    }

    _logPlayback('state_change ${_playbackLogContext(playerState)}');
  }

  String _playbackLogContext(BassPlaybackSnapshot playerState) {
    final track = state.track;
    final trackKind = track == null
        ? 'none'
        : track.isLocal
        ? 'local'
        : 'remote';
    final source = _singleLine(track?.sourceLabel ?? 'none');
    final quality = _singleLine(track?.qualityLabel ?? 'none');
    final title = _singleLine(track?.title ?? 'none');
    return 'state=${playerState.processingState.name} '
        'playing=${playerState.playing} positionMs=${playerState.position.inMilliseconds} '
        'bufferedMs=${playerState.bufferedPosition.inMilliseconds} '
        'durationMs=${playerState.duration?.inMilliseconds ?? -1} '
        'trackKind=$trackKind source=$source quality=$quality '
        'queueIndex=$_queueIndex title="$title"';
  }

  void _logPlayback(String message) {
    unawaited(AppLogger.write('player-playback', message));
  }

  String _singleLine(String value) =>
      value.replaceAll(RegExp(r'[\r\n]+'), ' ').replaceAll('"', "'").trim();

  Future<void> _recoverStalledPlayback(
    String trackId,
    Object? requestToken,
  ) async {
    final pauseGeneration = _sleepTimerPauseGeneration;
    if (_softStallRecoveryAttempts == 0) {
      _softStallRecoveryAttempts++;
      await AppLogger.write(
        'player',
        'playback stalled for ${_stallRecoveryDelay.inSeconds}s; '
            'restarting transport at ${state.position.inMilliseconds}ms',
      );
      try {
        if (!mounted || pauseGeneration != _sleepTimerPauseGeneration) return;
        unawaited(
          AppLogger.write(
            'player-control',
            'pause_request source=stall_recovery',
          ),
        );
        await _audioHandler.pause();
        if (!mounted ||
            pauseGeneration != _sleepTimerPauseGeneration ||
            state.loading ||
            state.track?.id != trackId ||
            !identical(_requestToken, requestToken)) {
          return;
        }
        await _audioHandler.play();
      } catch (error) {
        _handlePlaybackError(error);
      }
      return;
    }

    _handlePlaybackError(
      TimeoutException('网络音频持续缓冲，自动切换备用音源', _stallRecoveryDelay),
    );
  }

  void _recordPlaybackProgress(Duration position) {
    final track = state.track;
    if (track == null ||
        track.isLocal ||
        !state.playing ||
        state.processingState != PlayerProcessingState.ready) {
      return;
    }
    final progress = position - _stallProgressAnchor;
    if (progress >= _stallProgressResetThreshold || progress.isNegative) {
      _softStallRecoveryAttempts = 0;
      _stallProgressAnchor = position;
    }
  }

  void _cancelStallRecoveryTimer() {
    _stallRecoveryTimer?.cancel();
    _stallRecoveryTimer = null;
  }

  void _resetStallRecovery({Duration position = Duration.zero}) {
    _cancelStallRecoveryTimer();
    _softStallRecoveryAttempts = 0;
    _stallProgressAnchor = position;
  }

  void _scheduleEqualizerApply(EqualizerSettings settings) {
    unawaited(
      _audioHandler.setEqualizer(settings.toBassConfiguration()).catchError((
        Object error,
        StackTrace stackTrace,
      ) {
        return AppLogger.write('player-equalizer', 'apply failed: $error');
      }),
    );
  }

  @Deprecated('改用 playQueue，队列项已是 QueueItem')
  Future<void> playFromHistory(DownloadHistoryEntry entry) async {
    final item = QueueItem.fromHistory(entry);
    if (item == null) {
      state = state.copyWith(error: '歌曲不可播放');
      return;
    }
    await playQueue([item], origin: entry.source.label);
  }

  @Deprecated('改用 playQueue，队列项已是 QueueItem')
  Future<void> playFromHistoryQueue(
    DownloadHistoryEntry entry,
    List<DownloadHistoryEntry> queue,
  ) {
    return _playConvertedHistoryQueue(entry, queue);
  }

  @Deprecated('改用 playQueue，队列项已是 QueueItem')
  Future<void> playFromPlaylistQueue(
    DownloadHistoryEntry entry,
    List<DownloadHistoryEntry> queue,
  ) {
    return _playConvertedHistoryQueue(entry, queue);
  }

  /// 旧入口的公共实现：整列表转成 QueueItem，并让 startIndex 落在被点那首上。
  Future<void> _playConvertedHistoryQueue(
    DownloadHistoryEntry entry,
    List<DownloadHistoryEntry> queue,
  ) {
    final items = <QueueItem>[];
    var startIndex = 0;
    for (final candidate in queue) {
      if (!candidate.isCompleted) continue;
      final item = QueueItem.fromHistory(candidate);
      // fromHistory 返回 null 表示这首既没有本地文件也没有源信息，
      // 直接不放进队列；startIndex 必须按转换后的长度算才不会错位。
      if (item == null) continue;
      if (candidate.id == entry.id) startIndex = items.length;
      items.add(item);
    }
    if (items.isEmpty) {
      state = state.copyWith(error: '歌曲不可播放');
      return Future<void>.value();
    }
    return playQueue(items, startIndex: startIndex, origin: entry.source.label);
  }

  /// Replaces a playlist queue after its remaining tracks finish loading,
  /// without restarting or seeking the active track.
  ///
  /// The replacement is ignored when the user has switched or edited the
  /// queue since [expectedQueue] began loading.
  bool expandPlaylistQueue({
    required List<DownloadHistoryEntry> expectedQueue,
    required List<DownloadHistoryEntry> expandedQueue,
  }) {
    final expected = _queueItemsFromHistory(expectedQueue);
    if (!_hasSameQueueIdentity(_queue, expected)) return false;

    final expanded = _queueItemsFromHistory(expandedQueue);
    if (expanded.length < _queue.length) return false;
    if (expanded.length == _queue.length) return true;

    final current = _hasCurrentQueueTrack ? _queue[_queueIndex] : null;
    final nextIndex = current == null
        ? -1
        : expanded.indexWhere((item) => item.id == current.id);
    if (current != null && nextIndex < 0) return false;

    _queue = expanded;
    _queueIndex = nextIndex;
    // 整个歌单的曲目都到齐了，续页游标随之作废。
    _queueContinuation = null;
    _queueDrained = true;
    _rebuildPlayOrder(anchorIndex: _queueIndex);
    _syncQueueAvailability();
    _persistFullSession();
    return true;
  }

  Future<void> playFromFile(String path) async {
    _pendingRestoredSession = null;
    _clearQueue();
    await _playLocal(PlayerTrack.fromFile(path));
  }

  /// 把一首歌插到当前曲之后。
  ///
  /// 不去重：同一首歌本来就允许在队列里排队多次（用户可能就想连听两遍），
  /// 所有定位都用队列索引完成。
  @Deprecated('改用 playQueue，队列项已是 QueueItem')
  Future<void> enqueueNext(DownloadHistoryEntry entry) async {
    final item = QueueItem.fromHistory(entry);
    if (item == null) {
      state = state.copyWith(error: '文件不存在');
      return;
    }
    _enqueueQueueItemNext(item);
  }

  /// 把一首歌接到播放队列末尾（歌曲列表的「加入播放队列」）。
  ///
  /// 和「下一首播放」的区别只在于插入位置：这里不动当前曲、不切歌，
  /// 正在听的那首照常播完，之后才轮到新加的歌。
  Future<void> enqueueLast(DownloadHistoryEntry entry) async {
    final item = QueueItem.fromHistory(entry);
    if (item == null) {
      state = state.copyWith(error: '文件不存在');
      return;
    }
    await enqueueLastItem(item);
  }

  void _enqueueQueueItemNext(QueueItem item) {
    final next = List<QueueItem>.of(_queue);
    final current = _hasCurrentQueueTrack ? _queueIndex : -1;
    final insertAt = current >= 0 ? current + 1 : next.length;
    next.insert(insertAt, item);
    _queue = List<QueueItem>.unmodifiable(next);
    if (current >= 0) {
      // 插入点在当前曲之后，索引不变；只有插到前面才需要右移。
      _queueIndex = insertAt <= current ? current + 1 : current;
    }
    _rebuildPlayOrder(
      anchorIndex: _queueIndex,
      // 随机模式下新插入的项必须紧跟着播，否则用户点"下一首"要碰运气。
      forcedNextIndex: current >= 0 ? insertAt : null,
    );
    _syncQueueAvailability();
    _persistFullSession();
  }

  // ── 队列续页 ────────────────────────────────────────────────────────────────
  //
  // 歌单/榜单是按页拉的，队列里只有已加载的那几页。续页要解决两个场景：
  //   ① 播到当前页最后一首自动切下一首时（_autoAdvanceAfterCompletion）；
  //   ② 用户手动点「下一首」时队列刚好在末尾。
  // 另外在剩 2 首的时候提前取，这样正常连播时用户感觉不到断点。

  /// 队列快见底时提前把下一页取回来。
  void _maybePrefetchContinuation() {
    if (_queueContinuation == null ||
        _queueDrained ||
        _extendingQueue ||
        !_hasCurrentQueueTrack) {
      return;
    }
    if (_queue.length - 1 - _queueIndex <= 2) {
      unawaited(_extendQueue());
    }
  }

  /// 把 [QueueContinuation] 取到的下一页接到队尾。
  ///
  /// 三条硬约束：
  /// ① 串行：预取与「下一首」可能同时触发，重入会把同一页追加两遍；
  /// ② 认身份：取数期间用户可能换了整队列（[playQueue] 会换掉 field），
  ///   回来的数据必须丢掉，不能接到新队列上；
  /// ③ 只追加不重排：随机模式下不能重洗已经排好的顺序，否则"上一首"会乱。
  ///
  /// 返回 true 表示真的追加了内容。
  Future<bool> _extendQueue() async {
    final continuation = _queueContinuation;
    if (continuation == null || _extendingQueue || _queueDrained) return false;
    _extendingQueue = true;
    try {
      final incoming = await continuation();
      if (!mounted || !identical(continuation, _queueContinuation)) {
        return false;
      }
      if (incoming.isEmpty) {
        // 上游明确没有更多了，之后不必再问。
        _queueDrained = true;
        return false;
      }
      final known = {for (final item in _queue) item.id};
      final appended = <QueueItem>[
        for (final item in incoming)
          if (item.isPlayable && !known.contains(item.id)) item,
      ];
      if (appended.isEmpty) return false;
      final previousLength = _queue.length;
      _queue = List<QueueItem>.unmodifiable([..._queue, ...appended]);
      _extendPlayOrder(previousLength);
      _syncQueueAvailability();
      _persistFullSession();
      return true;
    } catch (error) {
      // 取失败不清 continuation：下次播到末尾还能再试。
      unawaited(AppLogger.write('player', '队列续页失败: $error'));
      return false;
    } finally {
      _extendingQueue = false;
    }
  }

  /// 追加项之后把播放顺序接上。
  ///
  /// 顺序模式直接补齐下标；随机模式把新增项打乱后接到末尾（已播过的部分不动）。
  /// 顺序表本来就与队列长度对不上时（说明中途被重洗过），按当前曲重建。
  void _extendPlayOrder(int previousLength) {
    if (_playOrder.length != previousLength) {
      _rebuildPlayOrder(anchorIndex: _hasCurrentQueueTrack ? _queueIndex : -1);
      return;
    }
    if (state.playbackMode == PlayerPlaybackMode.shuffle) {
      final added = [
        for (var index = previousLength; index < _queue.length; index++) index,
      ]..shuffle(_random);
      _playOrder = [..._playOrder, ...added];
      return;
    }
    _playOrder = List<int>.generate(_queue.length, (index) => index);
    if (_hasCurrentQueueTrack) _playOrderCursor = _queueIndex;
  }

  Future<void> playPrevious() {
    final loading = state.loading || _transportSuppressionToken != null;
    // 3 秒规则：已经听进去了就只是回本曲开头；刚开播才当作"切上一项"。
    // 主流播放器（Spotify / iOS / QQ 音乐）都是这个手感，能有效避免误触。
    if (!loading &&
        state.track != null &&
        state.position >= _previousRestartPosition) {
      return _restartCurrentTrack();
    }
    final previousIndex = _previousQueueIndex;
    if (previousIndex == null) {
      // 加载中还没有上一首时不能去找引擎重启（此时没有可定位的流）。
      if (loading) return Future<void>.value();
      return state.track == null
          ? Future<void>.value()
          : _restartCurrentTrack();
    }
    return _playQueueIndex(previousIndex);
  }

  Future<void> playNext() async {
    if (!mounted) return;
    final serial = _transitionSerial;
    var nextIndex = _nextQueueIndex();
    if (nextIndex == null && _queueContinuation != null && !_queueDrained) {
      // 队列末尾很可能只是「这一页的末尾」：补一页再判断有没有下一首。
      // 不补的话用户听到的是「到 100 首就没了」，而歌单其实还有好几百首。
      if (await _extendQueue()) {
        if (!mounted || serial != _transitionSerial) return;
        nextIndex = _nextQueueIndex();
      }
    }
    if (nextIndex == null) {
      // 顺序播放到末尾就停在这里：不回绕、不报错，也不拿"重播本曲"糊弄用户。
      // 只有根本没队列（单文件直放）时才退化成重播。
      if (_queue.isEmpty && state.track != null && !state.loading) {
        await _restartCurrentTrack();
      }
      return;
    }
    if (nextIndex == _queueIndex) {
      // 队列里只有这一首（或单曲循环）：没有可切的下一项，重播本曲。
      // 还在加载时没有流可重播，忽略这次点击即可。
      if (state.loading || _transportSuppressionToken != null) return;
      await _restartCurrentTrack();
      return;
    }
    return _playQueueIndex(nextIndex);
  }

  Future<void> playQueueItem(int index) {
    // 加载 / 缓冲期间也允许点击：新选择直接作废上一首的加载。
    return _playQueueIndex(index, resetPlayOrder: true);
  }

  // ── 队列编辑 ────────────────────────────────────────────────────────────────
  //
  // 编辑队列完全不碰播放引擎：不切歌、不重载、不换请求令牌。
  // 唯一必须跟着一起变的是 [_queueIndex]——它是"此刻这声音对应队列里哪一项"
  // 的唯一锚点，重排或删除之后如果不按同一首歌重新算出来，下一首 / 上一首 /
  // 锁屏队列高亮会一起错位。每次改完都要重建播放顺序（随机模式下顺序是洗牌
  // 结果，长度一变就对不上）、同步系统队列、落盘快照，三件事缺一不可。

  /// 把第 [from] 项移动到 [to]。
  ///
  /// [to] 按「已经移除 [from] 之后的列表」计算（与 `List.insert` 一致），
  /// `ReorderableListView.onReorderItem` 给的坐标就是这个约定。
  void moveQueueItem(int from, int to) {
    if (from < 0 || from >= _queue.length) return;
    final target = to.clamp(0, _queue.length - 1);
    if (from == target) return;

    final next = List<QueueItem>.of(_queue);
    next.insert(target, next.removeAt(from));

    // 当前项必须继续指向同一首歌：
    // - 被移动的就是当前项，它自己走到 target；
    // - 从当前项前面拿走的项落到它后面（或原地附近），当前项左移一位；
    // - 反之从后面移到前面，当前项右移一位。
    if (_queueIndex == from) {
      _queueIndex = target;
    } else if (from < _queueIndex && target >= _queueIndex) {
      _queueIndex--;
    } else if (from > _queueIndex && target <= _queueIndex) {
      _queueIndex++;
    }

    _queue = List<QueueItem>.unmodifiable(next);
    _rebuildPlayOrder(anchorIndex: _queueIndex);
    _syncQueueAvailability();
    _persistFullSession();
  }

  /// 删除队列第 [index] 项，返回是否真的删掉了。
  ///
  /// 正在播放的那一项拒绝删除：它既是播放引擎的当前曲目，也是 [_queueIndex]
  /// 指向的对象；删掉它就只能偷偷切歌，用户会听到"点删除却跳了一首"。
  /// 所以这里直接拒绝，由 UI 负责禁用入口并给提示。
  bool removeQueueItemAt(int index) {
    if (index < 0 || index >= _queue.length) return false;
    if (index == _queueIndex) return false;

    final next = List<QueueItem>.of(_queue)..removeAt(index);
    // 删掉当前项之前的项时索引必须左移，否则会指向下一首。
    if (index < _queueIndex) _queueIndex--;

    _queue = List<QueueItem>.unmodifiable(next);
    _rebuildPlayOrder(anchorIndex: _queueIndex);
    _syncQueueAvailability();
    _persistFullSession();
    return true;
  }

  /// 清空队列，只留正在播放的这首并把它挪到队首。
  ///
  /// "清空"对用户的意思是不再往下播，不是连正在听的这首也停掉，所以保留当前项。
  /// 保留而不是清空还有个副作用：[_queueIndex] 的含义不变，播放引擎不用被惊动。
  void clearPlaybackQueue() {
    if (!_hasCurrentQueueTrack) {
      _clearQueue();
      _persistFullSession();
      return;
    }
    if (_queue.length <= 1) return;

    _queue = List<QueueItem>.unmodifiable([_queue[_queueIndex]]);
    _queueIndex = 0;
    _rebuildPlayOrder(anchorIndex: _queueIndex);
    _syncQueueAvailability();
    _persistFullSession();
  }

  /// 把一首队列项插到当前曲之后（队列行内菜单的「下一首播放」）。
  ///
  /// 老的 [enqueueNext] 接收下载记录、已标记废弃但仍被其他页面调用；Dart 不
  /// 支持同名重载，所以队列项版本用这个更明确的名字，逻辑仍复用私有实现。
  void enqueueNextItem(QueueItem item) => _enqueueQueueItemNext(item);

  /// 把一首队列项接到队尾。
  ///
  /// 队列为空时没有「正在听的歌」可等，直接交给 [playQueue] 起播；否则只改
  /// 队列与播放顺序，不碰播放引擎 —— 用户点「加入播放队列」不是要点播。
  Future<void> enqueueLastItem(QueueItem item) async {
    if (!item.isPlayable) {
      state = state.copyWith(error: '歌曲不可播放');
      return;
    }
    if (_queue.isEmpty) {
      await playQueue([item]);
      return;
    }
    final previousLength = _queue.length;
    _queue = List<QueueItem>.unmodifiable([..._queue, item]);
    _extendPlayOrder(previousLength);
    _syncQueueAvailability();
    _persistFullSession();
  }

  Future<bool> _playLocal(
    PlayerTrack track, {
    MusicInfo? fallbackMusic,
    bool autoPlay = true,
    Duration initialPosition = Duration.zero,
    bool showErrors = true,
    bool recordHistory = true,
  }) async {
    final path = track.localPath;
    if (path == null || path.isEmpty || !File(path).existsSync()) {
      state = state.copyWith(error: '文件不存在');
      return false;
    }

    final token = Object();
    _requestToken = token;
    _transportSuppressionToken = token;
    _pendingSeekPosition = null;
    _cancelBufferedSeek();
    _pausedBySleepTimer = false;
    final pauseGeneration = _sleepTimerPauseGeneration;
    _currentMusic = fallbackMusic;
    _currentQuality = Quality.tryFromCode(track.qualityLabel);
    _logPlayback(
      'load_start kind=local source=${_singleLine(track.sourceLabel)} '
      'quality=${_singleLine(track.qualityLabel)} '
      'initialPositionMs=${initialPosition.inMilliseconds} autoPlay=$autoPlay '
      'title="${_singleLine(track.title)}"',
    );
    state = state.beginTrackLoading(
      nextTrack: track,
      canPlayPrevious: _canPlayPrevious,
      canPlayNext: _canPlayNext,
      queue: List<QueueItem>.unmodifiable(_queue),
      queueIndex: _queueIndex,
    );
    _completionHandledForTrackId = null;

    await _beginAudioTransition(
      token,
      _buildMediaItem(track, artUri: _networkArtworkUri(track.coverUrl)),
    );
    if (!identical(_requestToken, token)) return false;

    try {
      // Reading embedded tags on a large lossless file can burn the whole
      // 8 s budget before the audio pipeline is even touched. Start the read
      // here but let the player load in parallel, then fold the tags in once
      // playback is already under way.
      final tagsFuture = _readEmbeddedTagsForLocal(path);

      await _audioHandler.load(
        item: _buildMediaItem(
          track,
          artUri: _networkArtworkUri(track.coverUrl),
        ),
        sourceUri: File(path).uri,
        queueIndex: _hasCurrentQueueTrack ? _queueIndex : null,
      );
      if (!identical(_requestToken, token)) return false;
      final bufferedSeekTarget = await _seekAfterRestore(
        initialPosition,
        token,
      );
      if (!identical(_requestToken, token)) return false;
      _endTransportSuppression(token);
      state = state.copyWith(
        loading: false,
        playing: _audioHandler.playing,
        position: bufferedSeekTarget ?? _audioHandler.position,
        duration: _audioHandler.duration ?? Duration.zero,
        processingState: _mapProcessingState(_audioHandler.processingState),
        error: null,
      );
      if (bufferedSeekTarget != null) {
        _armBufferedSeek(bufferedSeekTarget, token: token);
      }
      _logPlayback(
        'load_ready kind=local positionMs=${state.position.inMilliseconds} '
        'durationMs=${state.duration.inMilliseconds} '
        'quality=${_singleLine(track.qualityLabel)} '
        'title="${_singleLine(track.title)}"',
      );
      _syncBluetoothMetadata(force: true);
      _syncQueueAvailability();
      if (recordHistory) _recordPlaybackHistory();
      _persistFullSession();
      if (!identical(_requestToken, token)) return false;
      if (autoPlay && pauseGeneration == _sleepTimerPauseGeneration) {
        await _audioHandler.play();
        if (!identical(_requestToken, token)) return false;
      }

      final embedded = await tagsFuture;
      if (!identical(_requestToken, token)) return false;
      var resolvedTrack = track;
      if (embedded != null) {
        resolvedTrack = track.withEmbeddedTags(embedded);
        state = state.copyWith(track: resolvedTrack);
        // Refreshes the system media session and Bluetooth metadata with the
        // tags that were still being read while playback started.
        _publishMediaMetadata(
          _buildMediaItem(
            resolvedTrack,
            duration: _audioHandler.duration,
            artUri: _networkArtworkUri(resolvedTrack.coverUrl),
          ),
        );
        _persistFullSession();
      }
      unawaited(_publishEmbeddedArtworkAfterEntrance(resolvedTrack, token));

      final rawLyrics = embedded?.lyrics;
      final embeddedLyrics = rawLyrics != null && rawLyrics.trim().isNotEmpty
          ? rawLyrics
          : null;
      if (embeddedLyrics != null) {
        state = state
            .withLoadedLyrics(
              info: LyricInfo(lyric: embeddedLyrics),
              parsed: KaraokeLyricsParser.parseEmbedded(embeddedLyrics),
            )
            .copyWith(
              position: _audioHandler.position,
              duration: _audioHandler.duration ?? state.duration,
              playing: _audioHandler.playing,
            );
        _syncBluetoothMetadata(force: true);
        return true;
      }

      if (fallbackMusic == null) {
        state = state.copyWith(lyricLoading: false);
        return true;
      }
      await _loadLyricsForMusic(
        fallbackMusic,
        token,
        logPrefix: 'local lyric load',
      );
      return identical(_requestToken, token);
    } catch (e) {
      await AppLogger.write('player', 'play local failed: $e');
      if (!identical(_requestToken, token)) return false;
      _audioHandler.failTrackTransition(e);
      _endTransportSuppression(token);
      _pendingSeekPosition = null;
      _cancelBufferedSeek();
      state = state.copyWith(
        loading: false,
        lyricLoading: false,
        playing: false,
        processingState: PlayerProcessingState.idle,
        error: showErrors ? '无法播放这个文件：$e' : null,
      );
      return false;
    }
  }

  Future<void> pauseForSleepTimer() async {
    unawaited(
      AppLogger.write('player-control', 'pause_request source=sleep_timer'),
    );
    // Leave an in-flight load intact, but revoke its permission to autoplay.
    _sleepTimerPauseGeneration++;
    _pausedBySleepTimer = true;
    _completionHandledForTrackId = state.track?.id;
    _resetStallRecovery(position: state.position);
    await _audioHandler.pause();
    if (!mounted) return;
    state = state.copyWith(playing: false);
    _persistPositionCheckpoint();
  }

  Future<void> toggle() async {
    if (state.loading ||
        state.track == null ||
        _transportSuppressionToken != null) {
      return;
    }
    _resetStallRecovery(position: state.position);
    final pendingRestore = _pendingRestoredSession;
    if (pendingRestore != null &&
        _audioHandler.processingState == BassProcessingState.idle) {
      await _restorePersistedSession(
        pendingRestore,
        autoPlay: true,
        showErrors: true,
      );
      return;
    }
    if (_audioHandler.playing) {
      unawaited(
        AppLogger.write('player-control', 'pause_request source=app_toggle'),
      );
      await _audioHandler.pause();
      _persistPositionCheckpoint();
    } else {
      await _audioHandler.play();
    }
  }

  Future<void> seek(Duration position) async {
    final clamped = _clampSeekTarget(position);
    // 还在加载 / 切换音源时不能立即 seek：BASS 那边还没有可定位的流。
    // 直接丢弃会让滑块弹回原位，用户看到的就是「点了没反应」，所以先记住
    // 目标位置并让 UI 停在松手处，流就绪后由 _seekAfterRestore 补上。
    // 注意这时 state.track 可能仍是 null，不能因为没曲目就把请求丢了。
    if (state.loading || _transportSuppressionToken != null) {
      _cancelBufferedSeek();
      _pendingSeekPosition = clamped;
      state = state.copyWith(position: clamped);
      unawaited(
        AppLogger.write(
          'player-control',
          'seek_deferred positionMs=${clamped.inMilliseconds} '
              'loading=${state.loading} suppressing=${_transportSuppressionToken != null}',
        ),
      );
      return;
    }
    if (state.track == null) return;
    // 新的一次定位（拖进度条 / 点歌词）以最后一次为准，旧目标作废。
    _cancelBufferedSeek();
    final trackId = state.track!.id;
    try {
      await _audioHandler.seek(clamped);
    } catch (error) {
      if (!mounted || state.track?.id != trackId) return;
      if (_isSeekWaitingForBuffer(error)) {
        // 远端流还没下到目标位置，BASS 会报「位置无效」。流还在后台下载，
        // 先记住目标、界面停在目标处，等缓冲追上自动补跳（别把跳转吞掉）。
        _armBufferedSeek(clamped);
        return;
      }
      // 其它失败（本地文件、流已失效）不要静默弹回，记一笔，
      // 并把进度对齐到真实播放位置，免得界面停在一个到不了的进度上。
      await AppLogger.write(
        'player-control',
        'seek_failed positionMs=${clamped.inMilliseconds}: $error',
      );
      if (!mounted || state.track?.id != trackId) return;
      state = state.copyWith(position: _audioHandler.position);
      return;
    }
    if (!mounted || state.track?.id != trackId) return;
    // BASS 的位置读数有 50ms 粒度，seek 刚结束时可能还读到旧值。
    // 先按拖动目标显示，下一个 tick 再用真实位置校准，避免"弹回再跳"。
    state = state.copyWith(position: clamped);
    _resetStallRecovery(position: state.position);
    _persistPositionCheckpoint();
  }

  /// 只有远端流「目标还没下载到」这一种失败值得等缓冲；本地文件和其它
  /// BASS 错误（流已释放、格式不支持等）必须按失败处理，不然会白等超时。
  bool _isSeekWaitingForBuffer(Object error) {
    final track = state.track;
    if (track == null || track.isLocal) return false;
    return error is BassPlayerException && error.code == _bassErrorPosition;
  }

  void _cancelBufferedSeek() {
    _bufferedSeekGeneration++;
    _bufferedSeekRetryTimer?.cancel();
    _bufferedSeekRetryTimer = null;
    _bufferedSeekTarget = null;
    _bufferedSeekStopwatch?.stop();
    _bufferedSeekStopwatch = null;
    _bufferedSeekAttempts = 0;
    _bufferedSeekInFlight = false;
  }

  void _armBufferedSeek(Duration target, {Object? token, Duration? timeout}) {
    _cancelBufferedSeek();
    final effectiveToken = token ?? _requestToken;
    final effectiveTimeout = timeout ?? _bufferedSeekTimeout;
    final generation = _bufferedSeekGeneration;
    _bufferedSeekTarget = target;
    _bufferedSeekStopwatch = Stopwatch()..start();
    state = state.copyWith(position: target);
    _bufferedSeekRetryTimer = Timer.periodic(_bufferedSeekRetryInterval, (_) {
      unawaited(
        _retryBufferedSeek(
          generation: generation,
          target: target,
          token: effectiveToken,
          timeout: effectiveTimeout,
        ),
      );
    });
    unawaited(
      AppLogger.write(
        'player-control',
        'seek_buffered_wait positionMs=${target.inMilliseconds} '
            'timeoutMs=${effectiveTimeout.inMilliseconds}',
      ),
    );
  }

  Future<void> _retryBufferedSeek({
    required int generation,
    required Duration target,
    required Object? token,
    required Duration timeout,
  }) async {
    if (!mounted || generation != _bufferedSeekGeneration) return;
    if (!identical(_requestToken, token) || state.track == null) {
      _cancelBufferedSeek();
      return;
    }
    final stopwatch = _bufferedSeekStopwatch;
    if (stopwatch != null && stopwatch.elapsed >= timeout) {
      final elapsedMs = stopwatch.elapsedMilliseconds;
      final attempts = _bufferedSeekAttempts;
      _cancelBufferedSeek();
      if (!mounted) return;
      state = state.copyWith(position: _audioHandler.position);
      unawaited(
        AppLogger.write(
          'player-control',
          'seek_buffered_timeout positionMs=${target.inMilliseconds} '
              'waitedMs=$elapsedMs attempts=$attempts',
        ),
      );
      return;
    }
    if (_bufferedSeekInFlight) return;
    _bufferedSeekInFlight = true;
    _bufferedSeekAttempts++;
    try {
      await _audioHandler.seek(target);
      if (!mounted || generation != _bufferedSeekGeneration) return;
      final elapsedMs = _bufferedSeekStopwatch?.elapsedMilliseconds ?? -1;
      final attempts = _bufferedSeekAttempts;
      _cancelBufferedSeek();
      if (!mounted || state.track == null) return;
      state = state.copyWith(position: target);
      _resetStallRecovery(position: state.position);
      _persistPositionCheckpoint();
      unawaited(
        AppLogger.write(
          'player-control',
          'seek_buffered_ok positionMs=${target.inMilliseconds} '
              'waitedMs=$elapsedMs attempts=$attempts',
        ),
      );
    } catch (error) {
      if (generation != _bufferedSeekGeneration) return;
      if (_isSeekWaitingForBuffer(error)) {
        // 还没下载到目标位置，等下一拍再试。
        return;
      }
      final elapsedMs = _bufferedSeekStopwatch?.elapsedMilliseconds ?? -1;
      final attempts = _bufferedSeekAttempts;
      _cancelBufferedSeek();
      if (!mounted || !identical(_requestToken, token)) return;
      state = state.copyWith(position: _audioHandler.position);
      unawaited(
        AppLogger.write(
          'player-control',
          'seek_buffered_failed positionMs=${target.inMilliseconds} '
              'waitedMs=$elapsedMs attempts=$attempts: $error',
        ),
      );
    } finally {
      if (generation == _bufferedSeekGeneration) {
        _bufferedSeekInFlight = false;
      }
    }
  }

  /// 进度条目标位置对齐到 [0, duration]，duration 未知时不截断。
  Duration _clampSeekTarget(Duration position) {
    if (position <= Duration.zero) return Duration.zero;
    final duration = state.duration;
    if (duration > Duration.zero && position > duration) return duration;
    return position;
  }

  void cyclePlaybackMode() {
    final next = switch (state.playbackMode) {
      PlayerPlaybackMode.sequence => PlayerPlaybackMode.shuffle,
      PlayerPlaybackMode.shuffle => PlayerPlaybackMode.repeatOne,
      PlayerPlaybackMode.repeatOne => PlayerPlaybackMode.sequence,
    };
    setPlaybackMode(next);
  }

  void setPlaybackMode(PlayerPlaybackMode mode) {
    if (mode == state.playbackMode) return;
    state = state.copyWith(playbackMode: mode);
    _rebuildPlayOrder(anchorIndex: _queueIndex);
    _publishPlaybackMode();
    _syncQueueAvailability();
    _persistFullSession();
  }

  Future<void> _playQueueIndex(int index, {bool resetPlayOrder = false}) async {
    if (index < 0 || index >= _queue.length) {
      _syncQueueAvailability();
      return;
    }
    final serial = ++_transitionSerial;
    // 立刻作废上一首仍在解析 / 加载的请求：后面的离线查找本身也是 await，
    // 旧请求可能在这段间隙里加载完成并抢走播放。
    _requestToken = Object();
    _cancelBufferedSeek();
    _queueIndex = index;
    if (resetPlayOrder) {
      _rebuildPlayOrder(anchorIndex: index);
    } else {
      _alignPlayOrderCursor(index);
    }
    final loaded = await _playQueueEntry(_queue[index], serial: serial);
    // 等待期间用户可能已经点了别的歌或换了整队列（旧请求的 token 会被作废，
    // 返回 false）。那不是"坏项"，不能拿它去推进队列，也不能让旧请求继续
    // 做换歌成功后的预取。
    if (!mounted || serial != _transitionSerial || _queueIndex != index) return;
    if (loaded) {
      _consecutiveLoadFailures = 0;
      // 换歌成功后看一眼是不是快到页尾，提前把下一页取回来。
      _maybePrefetchContinuation();
      return;
    }
    // 手动切歌和自动续播都一样：坏项不占位，直接顺延（有 3 次上限兜底）。
    await _skipUnplayableAfterFailure();
  }

  /// 队列项 → 实际加载。这里是本地 / 远程唯一的分叉点：
  /// - 本地项有真实文件路径，走 [_playLocal]；
  /// - 远程项只有源引用，走 [_playRemoteMusic] 现解析直链。
  ///
  /// 返回 false 表示这一项没能播起来，由调用方决定是否顺延到下一项。
  Future<bool> _playQueueEntry(QueueItem item, {required int serial}) async {
    _pendingRestoredSession = null;
    if (item.isLocal) {
      final path = item.localPath?.trim();
      if (path == null || path.isEmpty) {
        state = state.copyWith(error: '文件不存在');
        return Future<bool>.value(false);
      }
      // 同一首本地曲再点一次，不必重读文件：回到开头继续播就行。
      // 加载中则重新走一遍加载，不能拿还没准备好的流去 seek。
      if (!state.loading &&
          _transportSuppressionToken == null &&
          state.track?.localPath == path) {
        return _restartCurrentTrack();
      }
      return _playLocal(
        PlayerTrack.fromQueueItem(item),
        fallbackMusic: item.music,
      );
    }
    final music = item.music;
    if (music == null) {
      state = state.copyWith(error: '歌曲不可播放');
      return Future<bool>.value(false);
    }
    if (!state.loading &&
        _transportSuppressionToken == null &&
        state.track?.id == item.id) {
      return _restartCurrentTrack();
    }
    // 已经下到手机的曲目优先播本地文件：飞行模式、弱网下都能听，也不占带宽。
    // 队列项本身仍然是「远程」类型，所以下载/删除不影响队列结构。
    final offlinePath = await _offlinePathFor(music);
    // 查离线文件的 await 期间用户可能已经点了另一首：旧请求直接退出，
    // 否则晚到的一步会把刚起播的新歌抢掉。
    if (!mounted || serial != _transitionSerial) return false;
    if (offlinePath != null) {
      return _playLocal(
        PlayerTrack(
          id: item.id,
          kind: PlayerTrackKind.localFile,
          title: item.displayTitle,
          artist: item.displayArtist,
          album: item.album,
          sourceLabel: item.sourceLabel,
          qualityLabel: item.qualityCode ?? '',
          coverUrl: item.coverUrl,
          localPath: offlinePath,
        ),
        fallbackMusic: music,
      );
    }
    final qualityCode = item.qualityCode;
    return _playRemoteMusic(
      music,
      quality: qualityCode == null ? null : Quality.tryFromCode(qualityCode),
    );
  }

  /// 查离线索引并确认文件真的在；不在就返回 null（照常走网络）。
  Future<String?> _offlinePathFor(MusicInfo music) async {
    final entry = _ref
        .read(offlineStoreProvider.notifier)
        .find(music.source.code, music.id);
    if (entry == null) return null;
    try {
      final file = await entry.resolveFile();
      return await file.exists() ? file.path : null;
    } catch (_) {
      return null;
    }
  }

  /// 加载失败后顺延到下一个可播项。
  ///
  /// 连续失败达到上限就停下来并保留最后一次的错误提示：既不能无限重试，
  /// 也不能因为队首几首坏文件就把整个队列判死刑。
  Future<void> _skipUnplayableAfterFailure() async {
    if (!mounted) return;
    _consecutiveLoadFailures++;
    // 这一项确认播不出来：记进 24 小时黑名单，自动续播时不再反复拉它。
    _rememberFailedTrack();
    if (_consecutiveLoadFailures >= _maxConsecutiveLoadFailures) {
      _consecutiveLoadFailures = 0;
      // 失败文案已经由具体加载路径写进 state.error。这里再 copyWith 一次同样的
      // 文案，会让监听方收到两条内容完全相同的错误（state 每次都是新实例）。
      _logPlayback(
        'skip_stop consecutiveFailures=$_maxConsecutiveLoadFailures '
        'queueIndex=$_queueIndex',
      );
      return;
    }
    final nextIndex = _nextQueueIndex();
    if (nextIndex == null || nextIndex == _queueIndex) {
      // 后面没有可去的项了：停在原地，把失败提示留给用户看。
      // 队列与索引都没变，不需要再同步一次可用性，否则会把同一条 error 又广播一遍。
      _consecutiveLoadFailures = 0;
      return;
    }
    _logPlayback(
      'skip_next failedIndex=$_queueIndex nextIndex=$nextIndex '
      'attempt=$_consecutiveLoadFailures',
    );
    await _playQueueIndex(nextIndex);
  }

  Future<bool> _restartCurrentTrack() async {
    // 还在加载时没有可定位的流；调用方（上一首 / 下一首 / 重播）自行决定跳过。
    if (state.loading || _transportSuppressionToken != null) return false;
    final pauseGeneration = _sleepTimerPauseGeneration;
    _completionHandledForTrackId = null;
    _cancelBufferedSeek();
    await _audioHandler.seek(Duration.zero);
    if (!mounted || pauseGeneration != _sleepTimerPauseGeneration) return false;
    // 显式把位置归零。暂停状态下引擎不再推送位置流，只靠流的话进度条会停在旧位置，
    // 用户按了"上一首"却看着时间没变。
    state = state.copyWith(position: Duration.zero);
    await _audioHandler.play();
    _persistPositionCheckpoint();
    return true;
  }

  void _autoAdvanceAfterCompletion() {
    if (_pausedBySleepTimer) return;
    final trackId = state.track?.id;
    if (trackId == null || _completionHandledForTrackId == trackId) return;
    _completionHandledForTrackId = trackId;
    if (state.playbackMode == PlayerPlaybackMode.repeatOne) {
      unawaited(_restartCurrentTrack());
      return;
    }
    final nextIndex = _nextPlayableQueueIndex();
    // 顺序播放到队尾：先看能不能补一页 —— 歌单/榜单只加载了前面几页时，
    // 「队尾」只是页尾，不是真的没有下一首。
    if (nextIndex == null && _queueContinuation != null && !_queueDrained) {
      unawaited(_continueAtQueueTail(trackId));
      return;
    }
    if (nextIndex == null || nextIndex == _queueIndex) return;
    unawaited(_playQueueIndex(nextIndex));
  }

  /// 播到页尾时补页再接着放。
  ///
  /// [completedTrackId] 用来防止「补页这几秒里用户已经切歌/暂停」还硬往下走。
  Future<void> _continueAtQueueTail(String completedTrackId) async {
    if (!await _extendQueue()) return;
    if (!mounted || state.track?.id != completedTrackId) return;
    final nextIndex = _nextPlayableQueueIndex();
    if (nextIndex == null || nextIndex == _queueIndex) return;
    await _playQueueIndex(nextIndex);
  }

  /// 自动续播专用：沿当前播放顺序找下一首，跳过 24 小时内确认播不出来的项。
  ///
  /// 不复用 [_nextQueueIndex]，因为它返回第一个候选就结束；这里要继续往后找。
  /// 手动「下一首」不走这个逻辑——用户想点就让他再试一次。
  int? _nextPlayableQueueIndex() {
    if (_queue.isEmpty || !_hasCurrentQueueTrack) {
      return _nextQueueIndex(automatic: true);
    }
    if (state.playbackMode == PlayerPlaybackMode.repeatOne) return _queueIndex;
    final cursor = _ensurePlayOrderCursor();
    for (var i = cursor + 1; i < _playOrder.length; i++) {
      final index = _playOrder[i];
      if (!_blockedTrackIds.contains(_queue[index].id)) return index;
    }
    // 顺序模式到队尾就停；随机模式原本会重洗再来一轮，这里保持一致。
    if (state.playbackMode == PlayerPlaybackMode.shuffle && _queue.length > 1) {
      return _nextQueueIndex(automatic: true);
    }
    return null;
  }

  /// 把下载记录列表转成队列项。转换不出来的（既无文件也无音源信息）直接丢，
  /// 不做任何按 id 的去重：队列允许同一首歌出现多次。
  List<QueueItem> _queueItemsFromHistory(List<DownloadHistoryEntry> entries) {
    final out = <QueueItem>[];
    for (final entry in entries) {
      if (!entry.isCompleted) continue;
      final item = QueueItem.fromHistory(entry);
      if (item == null) continue;
      out.add(item);
    }
    return out;
  }

  bool _hasSameQueueIdentity(List<QueueItem> first, List<QueueItem> second) {
    if (first.length != second.length) return false;
    for (var index = 0; index < first.length; index++) {
      if (first[index].id != second[index].id) return false;
    }
    return true;
  }

  void _clearQueue({bool syncState = true}) {
    _queue = const [];
    _queueIndex = -1;
    _playOrder = const [];
    _playOrderCursor = -1;
    _queueOrigin = null;
    _consecutiveLoadFailures = 0;
    _queueContinuation = null;
    _extendingQueue = false;
    _queueDrained = true;
    if (syncState) _syncQueueAvailability();
  }

  void _rebuildPlayOrder({required int anchorIndex, int? forcedNextIndex}) {
    if (anchorIndex < 0 || anchorIndex >= _queue.length) {
      _playOrder = const [];
      _playOrderCursor = -1;
      return;
    }
    if (state.playbackMode == PlayerPlaybackMode.shuffle) {
      final hasForcedNext =
          forcedNextIndex != null &&
          forcedNextIndex >= 0 &&
          forcedNextIndex < _queue.length &&
          forcedNextIndex != anchorIndex;
      final remaining = [
        for (var index = 0; index < _queue.length; index++)
          if (index != anchorIndex &&
              (!hasForcedNext || index != forcedNextIndex))
            index,
      ]..shuffle(_random);
      _playOrder = [
        anchorIndex,
        if (hasForcedNext) forcedNextIndex,
        ...remaining,
      ];
      _playOrderCursor = 0;
      return;
    }
    _playOrder = List<int>.generate(_queue.length, (index) => index);
    _playOrderCursor = anchorIndex;
  }

  void _alignPlayOrderCursor(int index) {
    if (_playOrder.length != _queue.length || !_playOrder.contains(index)) {
      _rebuildPlayOrder(anchorIndex: index);
      return;
    }
    _playOrderCursor = _playOrder.indexOf(index);
  }

  bool get _hasCurrentQueueTrack =>
      _queueIndex >= 0 && _queueIndex < _queue.length;

  /// 只读地查当前曲在 [_playOrder] 里的位置；顺序信息过期时返回 -1。
  /// 按钮可用性判断不能顺手重建顺序（随机模式会重洗），所以这里不改状态。
  int _cursorOf(int index) {
    if (_playOrder.length != _queue.length) return -1;
    return _playOrder.indexOf(index);
  }

  /// 推进播放前把游标对齐；顺序表失效就按当前曲重建，保证游标始终可信。
  int _ensurePlayOrderCursor() {
    if (!_hasCurrentQueueTrack) return -1;
    final cursor = _cursorOf(_queueIndex);
    if (cursor < 0) {
      _rebuildPlayOrder(anchorIndex: _queueIndex);
      return _playOrderCursor;
    }
    _playOrderCursor = cursor;
    return cursor;
  }

  bool get _canPlayPrevious {
    if (!_hasCurrentQueueTrack) return state.track != null;
    // 3 秒规则下"上一首"= 回到本曲开头，已经播过一段就永远可用。
    if (state.position >= _previousRestartPosition) return true;
    if (state.playbackMode == PlayerPlaybackMode.shuffle) return true;
    final cursor = _cursorOf(_queueIndex);
    if (cursor < 0) return true;
    return cursor > 0;
  }

  bool get _canPlayNext {
    if (!_hasCurrentQueueTrack) return state.track != null;
    if (state.playbackMode == PlayerPlaybackMode.shuffle) {
      // 随机模式在末尾会重新洗牌，永远还有"下一首"。
      return true;
    }
    // 顺序 / 单曲循环都走自然顺序：游标后面还有项才算有下一首，
    // 播到末尾就是没有（不回绕，手动切歌也一样）。
    final cursor = _cursorOf(_queueIndex);
    if (cursor < 0) return true;
    if (cursor + 1 < _playOrder.length) return true;
    // 队列是按页拼的：还有下一页可取时按钮不能变灰 —— 变灰就点不到，
    // 也就触发不了补页，用户会以为歌单只到这一页。
    return _queueContinuation != null && !_queueDrained;
  }

  int? get _previousQueueIndex {
    if (!_hasCurrentQueueTrack) return null;
    final cursor = _ensurePlayOrderCursor();
    if (cursor > 0) return _playOrder[cursor - 1];
    if (state.playbackMode != PlayerPlaybackMode.shuffle) return null;
    if (_playOrder.length < 2) return null;
    return _playOrder.last;
  }

  int? _nextQueueIndex({bool automatic = false}) {
    if (_queue.isEmpty) return null;
    if (!_hasCurrentQueueTrack) {
      if (state.track == null) return null;
      return _playOrder.isEmpty ? 0 : _playOrder.first;
    }
    if (automatic && state.playbackMode == PlayerPlaybackMode.repeatOne) {
      return _queueIndex;
    }
    final cursor = _ensurePlayOrderCursor();
    if (state.playbackMode == PlayerPlaybackMode.shuffle) {
      if (_queue.length == 1) return _queueIndex;
      if (cursor >= 0 && cursor + 1 < _playOrder.length) {
        return _playOrder[cursor + 1];
      }
      _rebuildPlayOrder(anchorIndex: _queueIndex);
      return _playOrder.length > 1 ? _playOrder[1] : _queueIndex;
    }
    // 顺序播放到末尾就停，不回绕到首项（列表循环由随机/单曲循环模式承担）。
    if (cursor < 0 || cursor + 1 >= _playOrder.length) return null;
    return _playOrder[cursor + 1];
  }

  void _syncQueueAvailability() {
    if (!mounted) return;
    final currentIndex = _hasCurrentQueueTrack ? _queueIndex : -1;
    _audioHandler.publishQueue([
      for (var index = 0; index < _queue.length; index++)
        _mediaItemForQueueItem(
          _queue[index],
          // 只有正在播的这首知道时长；其余项交给系统稍后自己补。
          duration: index == currentIndex ? state.duration : null,
        ),
    ], currentIndex: _hasCurrentQueueTrack ? _queueIndex : null);
    state = state.copyWith(
      canPlayPrevious: _canPlayPrevious,
      canPlayNext: _canPlayNext,
      queue: List<QueueItem>.unmodifiable(_queue),
      queueIndex: _queueIndex,
    );
  }

  Future<MediaItem> _mediaItemForTrack(
    PlayerTrack track, {
    Duration? duration,
  }) async {
    // ★ 锁屏 / 控制中心的封面必须落成**本地文件**。
    // audio_service 的 iOS 实现（AudioServicePlugin.m `setMediaItem`）只会从
    // `extras['artCacheFile']` 读本地路径来构造 MPMediaItemArtwork；纯网络
    // artUri 若没有缓存文件，`artwork` 会是 nil，锁屏卡片就没有缩略图。
    // 它自己会试着下载并缓存，但那一步失败时静默无日志，很难排查 ——
    // 这里自己先落盘，把不确定性消掉。
    final localArt = await _audioHandler.cacheArtwork(
      track.coverBytes,
      fallbackUrl: _networkArtworkUri(track.coverUrl)?.toString(),
    );
    return _buildMediaItem(
      track,
      duration: duration,
      artUri: localArt ?? _networkArtworkUri(track.coverUrl),
    );
  }

  Future<void> _publishEmbeddedArtworkAfterEntrance(
    PlayerTrack track,
    Object token,
  ) async {
    final bytes = track.coverBytes;
    if (bytes == null || bytes.isEmpty) return;
    await Future<void>.delayed(const Duration(milliseconds: 360));
    if (!identical(_requestToken, token)) return;
    final item = await _mediaItemForTrack(
      track,
      duration: _audioHandler.duration,
    );
    if (!identical(_requestToken, token)) return;
    _publishMediaMetadata(item);
  }

  /// 队列项的锁屏媒体描述。
  ///
  /// 这里只做同步拼装：远程项在队列里还没有直链，也不需要为了列表项去解析；
  /// 封面直接给签名后的网络地址，真正的本地封面落盘由 [_mediaItemForTrack]
  /// 在曲目加载完成时负责。本地项也不 stat 文件，避免首帧渲染时批量 IO。
  MediaItem _mediaItemForQueueItem(QueueItem item, {Duration? duration}) {
    final track = PlayerTrack.fromQueueItem(item);
    return _buildMediaItem(
      track,
      duration: duration,
      artUri: _networkArtworkUri(track.coverUrl),
    );
  }

  MediaItem _buildMediaItem(
    PlayerTrack track, {
    Duration? duration,
    Uri? artUri,
  }) {
    final album = track.album.trim();
    // 引擎还没解析出真实时长时，用搜索结果的 interval 兜底。
    // audio_service 会把 duration==null 写成 0，系统就不画锁屏进度条了。
    final resolvedDuration = (duration != null && duration > Duration.zero)
        ? duration
        : track.duration;
    final sourceDescription = [
      track.sourceLabel.trim(),
      track.qualityLabel.trim(),
    ].where((part) => part.isNotEmpty).join(' · ');
    return MediaItem(
      id: track.id,
      title: track.title.trim().isEmpty ? '未知歌曲' : track.title.trim(),
      artist: track.artist.trim().isEmpty ? '未知歌手' : track.artist.trim(),
      album: album.isEmpty ? null : album,
      duration: (resolvedDuration != null && resolvedDuration > Duration.zero)
          ? resolvedDuration
          : null,
      artUri: artUri,
      artHeaders: CoverImageSource.headersFor(artUri?.toString()),
      displayTitle: track.title,
      displaySubtitle: track.artist,
      displayDescription: sourceDescription.isEmpty ? null : sourceDescription,
      extras: {
        'trackKind': track.kind.name,
        'source': track.sourceLabel,
        'quality': track.qualityLabel,
      },
    );
  }

  void _publishMediaMetadata(MediaItem item) {
    _audioHandler.updateMediaMetadata(item);
    _bluetoothLyricMetadata.reset();
    _syncBluetoothMetadata(force: true);
  }

  void _syncBluetoothMetadata({bool force = false}) {
    if (!mounted) return;
    final track = state.track;
    final current = _audioHandler.currentMediaItem;
    if (track == null || current == null || current.id != track.id) return;

    final settings = _ref.read(settingsProvider);
    final canPublishLine =
        settings.bluetoothLyricEnabled &&
        state.playing &&
        !state.loading &&
        !state.buffering &&
        state.processingState != PlayerProcessingState.completed &&
        !state.lyrics.isEmpty;
    var lineIndex = -1;
    String? activeLine;
    if (canPublishLine) {
      lineIndex = state.lyrics.activeIndex(state.position);
      if (lineIndex >= 0 && lineIndex < state.lyrics.lines.length) {
        activeLine = state.lyrics.lines[lineIndex].text;
      }
    }
    final fullLyric = state.lyricInfo?.lyric.trim();
    try {
      final item = _bluetoothLyricMetadata.next(
        current: current,
        track: track,
        lineIndex: lineIndex,
        lineLyricEnabled: settings.bluetoothLyricEnabled,
        fullLyricEnabled: settings.bluetoothFullLyricEnabled,
        activeLine: activeLine,
        fullLyric: fullLyric,
        force: force,
      );
      if (item == null) return;
      _audioHandler.updateMediaMetadata(item);
    } catch (error) {
      _bluetoothLyricMetadata.reset();
      unawaited(
        AppLogger.write('player', 'bluetooth lyric metadata failed: $error'),
      );
    }
  }

  /// 播放页 / 锁屏卡片能直接用的封面地址。
  ///
  /// 优先级：MusicInfo 里已有的封面 → 用网关令牌现签的封面代理地址。
  /// 网关的 `/api/cover` 默认要 Bearer 头，而这两处都放不了请求头，
  /// 所以必须换成带 `tk` 查询参数的签名地址。
  String? _preferredArtworkUrl(MusicInfo music) {
    final cached = music.meta.picUrl?.trim();
    if (cached != null && cached.isNotEmpty) return cached;

    final client = _ref.read(gatewayClientProvider);
    final coverPath = music.raw['coverPath'];
    if (coverPath is String && coverPath.trim().isNotEmpty) {
      return signedCoverUrl(client, coverPath);
    }

    // NAS 曲目兜底：上游列表常常不给 cover 字段（文件里其实有内嵌封面），
    // 这时直接走 `/api/cover?id=<曲目id>`，由网关向 NAS 取内嵌图。
    // 只在 nas 源上这么做——在线平台的 id 不在本地库里，请求必然 404。
    if (music.source == MusicSource.nas && music.id.trim().isNotEmpty) {
      return signedCoverUrl(
        client,
        '/api/cover?id=${Uri.encodeComponent(music.id.trim())}',
      );
    }
    return null;
  }

  Uri? _networkArtworkUri(String? value) {
    final normalized = CoverImageSource.normalizeUrl(value, size: 500)?.trim();
    if (normalized == null || normalized.isEmpty) return null;
    final candidate = normalized.startsWith('//')
        ? 'https:$normalized'
        : normalized;
    final uri = Uri.tryParse(candidate);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    return uri;
  }

  void _publishPlaybackMode() {
    _audioHandler.updatePlaybackModes(
      // 顺序播放到队尾就停，对应系统的"不循环"。发 all 会让锁屏显示列表循环图标，
      // 与实际行为不符；单曲循环仍然映射成 one。
      repeatMode: state.playbackMode == PlayerPlaybackMode.repeatOne
          ? AudioServiceRepeatMode.one
          : AudioServiceRepeatMode.none,
      shuffleMode: state.playbackMode == PlayerPlaybackMode.shuffle
          ? AudioServiceShuffleMode.all
          : AudioServiceShuffleMode.none,
    );
  }

  Future<void> _handleSystemRepeatMode(
    AudioServiceRepeatMode repeatMode,
  ) async {
    // App 只有 顺序 / 随机 / 单曲循环 三态，没有独立的"列表循环"。
    // 锁屏上点出 all 时按顺序播放处理（不引入用户看不到的第四种模式）。
    final next = repeatMode == AudioServiceRepeatMode.one
        ? PlayerPlaybackMode.repeatOne
        : state.playbackMode == PlayerPlaybackMode.shuffle
        ? PlayerPlaybackMode.shuffle
        : PlayerPlaybackMode.sequence;
    setPlaybackMode(next);
    _publishPlaybackMode();
  }

  Future<void> _handleSystemShuffleMode(
    AudioServiceShuffleMode shuffleMode,
  ) async {
    final next = shuffleMode == AudioServiceShuffleMode.none
        ? state.playbackMode == PlayerPlaybackMode.shuffle
              ? PlayerPlaybackMode.sequence
              : state.playbackMode
        : PlayerPlaybackMode.shuffle;
    setPlaybackMode(next);
    _publishPlaybackMode();
  }

  void _hydrateRestoredSession(PlayerSessionSnapshot snapshot) {
    final restoredTrack = _playerTrackFromPersisted(snapshot.track);
    // 坏项会被丢掉，索引必须跟着重映射；按 id 反查在"同一首歌出现两次"时会
    // 定位到错误的那一份，所以这里用原始位置推算。
    final playable = <QueueItem>[];
    var mappedIndex = -1;
    for (var index = 0; index < snapshot.queue.length; index++) {
      final item = snapshot.queue[index];
      if (!item.isPlayable) continue;
      if (index == snapshot.queueIndex) mappedIndex = playable.length;
      playable.add(item);
    }
    _queue = List<QueueItem>.unmodifiable(playable);
    _queueIndex = mappedIndex;
    if (_queueIndex < 0) {
      // 快照索引失效（指向被过滤项或已越界）时退回用当前曲反查。
      _queueIndex = _queue.indexWhere(
        (item) => _itemMatchesTrack(item, restoredTrack),
      );
    }

    _currentMusic = snapshot.music;
    _currentQuality = _qualityForSnapshot(snapshot, restoredTrack);
    final playbackMode = _playbackModeFromCode(snapshot.playbackModeCode);
    final restoredDuration = snapshot.duration;
    final restoredPosition =
        restoredDuration > Duration.zero && snapshot.position > restoredDuration
        ? restoredDuration
        : snapshot.position;
    state = PlayerState(
      track: restoredTrack,
      loading: true,
      lyricLoading: true,
      playing: false,
      position: restoredPosition,
      duration: restoredDuration,
      processingState: PlayerProcessingState.loading,
      queue: List<QueueItem>.unmodifiable(_queue),
      queueIndex: _queueIndex,
      playbackMode: playbackMode,
    );
    _rebuildPlayOrder(anchorIndex: _queueIndex);
    _publishPlaybackMode();
    _syncQueueAvailability();
  }

  Future<void> _restorePersistedSession(
    PlayerSessionSnapshot snapshot, {
    bool autoPlay = false,
    bool showErrors = false,
  }) async {
    if (!identical(_pendingRestoredSession, snapshot)) return;
    final restoredTrack = _playerTrackFromPersisted(snapshot.track);
    final quality = _qualityForSnapshot(snapshot, restoredTrack);
    bool restored;

    if (restoredTrack.isLocal) {
      final path = restoredTrack.localPath?.trim();
      if (path != null && path.isNotEmpty && File(path).existsSync()) {
        restored = await _playLocal(
          restoredTrack,
          fallbackMusic: snapshot.music,
          autoPlay: autoPlay,
          initialPosition: snapshot.position,
          showErrors: showErrors,
          recordHistory: false,
        );
      } else if (snapshot.music != null) {
        // 本地文件没了，回退远程播放：同样要先等网关配置读完。
        if (!await _awaitGatewayConfig(snapshot)) return;
        restored = await _playRemoteMusic(
          snapshot.music!,
          quality: quality,
          autoPlay: autoPlay,
          initialPosition: snapshot.position,
          restoredTrack: PlayerTrack.fromMusic(
            music: snapshot.music!,
            quality: quality ?? snapshot.music!.bestQuality,
            url: '',
            coverUrl: restoredTrack.coverUrl,
          ),
          showErrors: showErrors,
          recordHistory: false,
        );
      } else {
        await AppLogger.write(
          'player',
          'discard restored local track because the file no longer exists: '
              '${restoredTrack.localPath}',
        );
        if (!identical(_pendingRestoredSession, snapshot)) return;
        _discardInvalidRestoredSession();
        return;
      }
    } else {
      final music = snapshot.music;
      if (music == null) {
        await AppLogger.write(
          'player',
          'discard restored remote track without MusicInfo: '
              '${restoredTrack.id}',
        );
        if (!identical(_pendingRestoredSession, snapshot)) return;
        _discardInvalidRestoredSession();
        return;
      }
      // 在线 / 服务器库曲目要靠网关解析播放地址，先等配置读盘完成。
      if (!await _awaitGatewayConfig(snapshot)) return;
      restored = await _playRemoteMusic(
        music,
        quality: quality,
        autoPlay: autoPlay,
        initialPosition: snapshot.position,
        restoredTrack: restoredTrack,
        showErrors: showErrors,
        recordHistory: false,
      );
    }

    if (restored && identical(_pendingRestoredSession, snapshot)) {
      _pendingRestoredSession = null;
      unawaited(
        AppLogger.write(
          'player',
          'restore_session ready track=${snapshot.track.id} autoPlay=$autoPlay',
        ),
      );
    } else if (!restored && identical(_pendingRestoredSession, snapshot)) {
      unawaited(
        AppLogger.write(
          'player',
          'restore_session failed track=${snapshot.track.id} autoPlay=$autoPlay',
        ),
      );
    }
  }

  /// 远程曲目恢复前等网关配置读完，返回 false 表示等待期间会话已作废。
  ///
  /// 网关地址在 SharedPreferences、令牌在钥匙串，配置是异步读出来的；冷启动
  /// 恢复流程往往比它更早跑到「解析播放地址」这一步，此时 `gatewayClientProvider`
  /// 还是 null，在线曲目会被当成「没配网关」掉进 JS 音源分支（没导过音源就
  /// 直接报错，而恢复路径 `showErrors=false`，失败是静默的），表现就是
  /// 「连着服务器时上次播放列表恢复不了」。
  Future<bool> _awaitGatewayConfig(PlayerSessionSnapshot snapshot) async {
    try {
      await _ref.read(gatewayConfigProvider.future);
    } catch (_) {
      // 配置读盘失败按「未配置网关」处理，后续走原有解析与提示。
    }
    return mounted && identical(_pendingRestoredSession, snapshot);
  }

  void _discardInvalidRestoredSession() {
    _pendingRestoredSession = null;
    _requestToken = Object();
    _transportSuppressionToken = null;
    _cancelBufferedSeek();
    _currentMusic = null;
    _currentQuality = null;
    _clearQueue(syncState: false);
    state = const PlayerState();
    _publishPlaybackMode();
    _syncQueueAvailability();
    _queueStoreOperation(_sessionStore.clear);
  }

  /// 返回 null 表示已完成（或没有要恢复的位置）；返回目标位置表示远端流
  /// 还没缓冲到那里，调用方要在加载收尾后交给 [_armBufferedSeek] 继续重试。
  Future<Duration?> _seekAfterRestore(Duration requested, Object token) async {
    // 加载途中用户拖过进度条：以那个目标为准，而不是「上次听到哪」。
    final pending = _pendingSeekPosition;
    _pendingSeekPosition = null;
    final wanted = pending ?? requested;
    if (wanted <= Duration.zero || !identical(_requestToken, token)) {
      return null;
    }
    final duration = _audioHandler.duration;
    final target =
        duration != null && duration > Duration.zero && wanted > duration
        ? duration
        : wanted;
    try {
      await _audioHandler.seek(target);
      if (pending != null) {
        await AppLogger.write(
          'player',
          'seek_flushed positionMs=${target.inMilliseconds}',
        );
      }
      return null;
    } catch (error, stackTrace) {
      await AppLogger.write(
        'player',
        'seek after restore non-fatal error target=${target.inMilliseconds}ms: $error\n'
            '$stackTrace',
      );
      if (identical(_requestToken, token) && _isSeekWaitingForBuffer(error)) {
        return target;
      }
      return null;
    }
  }

  void _schedulePositionCheckpoint() {
    if (state.track == null || _positionCheckpointTimer != null) return;
    _positionCheckpointTimer = Timer(_positionCheckpointInterval, () {
      _positionCheckpointTimer = null;
      _persistPositionCheckpoint();
    });
  }

  void _persistFullSession() {
    final track = state.track;
    if (track == null) return;
    final snapshot = PlayerSessionSnapshot(
      track: _persistedTrackFromPlayer(track),
      music: _currentMusic,
      qualityCode:
          _currentQuality?.code ??
          Quality.tryFromCode(track.qualityLabel)?.code,
      position: state.position,
      duration: state.duration,
      queue: List<QueueItem>.unmodifiable(_queue),
      queueIndex: _queueIndex,
      playbackModeCode: state.playbackMode.name,
    );
    final checkpoint = _checkpointForCurrentTrack();
    _queueStoreOperation(() async {
      await _sessionStore.writeSnapshot(snapshot);
      if (checkpoint != null) {
        await _sessionStore.writeCheckpoint(checkpoint);
      }
    });
  }

  void _persistPositionCheckpoint() {
    _positionCheckpointTimer?.cancel();
    _positionCheckpointTimer = null;
    final checkpoint = _checkpointForCurrentTrack();
    if (checkpoint == null) return;
    _queueStoreOperation(() => _sessionStore.writeCheckpoint(checkpoint));
  }

  PlayerSessionCheckpoint? _checkpointForCurrentTrack() {
    final track = state.track;
    if (track == null) return null;
    return PlayerSessionCheckpoint(
      trackId: track.id,
      position: state.position,
      duration: state.duration,
    );
  }

  void _queueStoreOperation(Future<void> Function() operation) {
    _persistChain = _persistChain.then((_) async {
      try {
        await operation();
      } catch (error) {
        await AppLogger.write('player', 'persist session failed: $error');
      }
    });
  }

  PlayerTrack _playerTrackFromPersisted(PersistedPlayerTrack track) {
    return PlayerTrack(
      id: track.id,
      kind: track.kindCode == PlayerTrackKind.localFile.name
          ? PlayerTrackKind.localFile
          : PlayerTrackKind.remote,
      title: track.title,
      artist: track.artist,
      album: track.album,
      sourceLabel: track.sourceLabel,
      qualityLabel: track.qualityLabel,
      coverUrl: track.coverUrl,
      localPath: track.localPath,
    );
  }

  PersistedPlayerTrack _persistedTrackFromPlayer(PlayerTrack track) {
    return PersistedPlayerTrack(
      id: track.id,
      kindCode: track.kind.name,
      title: track.title,
      artist: track.artist,
      album: track.album,
      sourceLabel: track.sourceLabel,
      qualityLabel: track.qualityLabel,
      coverUrl: track.coverUrl,
      localPath: track.localPath,
    );
  }

  bool _itemMatchesTrack(QueueItem item, PlayerTrack track) {
    if (item.id == track.id) return true;
    final path = track.localPath?.trim();
    if (path != null && path.isNotEmpty && item.localPath == path) return true;
    return false;
  }

  Quality? _qualityForSnapshot(
    PlayerSessionSnapshot snapshot,
    PlayerTrack track,
  ) {
    final stored = snapshot.qualityCode;
    return stored == null
        ? Quality.tryFromCode(track.qualityLabel)
        : Quality.tryFromCode(stored);
  }

  PlayerPlaybackMode _playbackModeFromCode(String code) {
    for (final mode in PlayerPlaybackMode.values) {
      if (mode.name == code) return mode;
    }
    return PlayerPlaybackMode.sequence;
  }

  Future<void> _loadLyricsForMusic(
    MusicInfo music,
    Object token, {
    required String logPrefix,
  }) async {
    // 配了网关就一律问网关要歌词：网关同时懂五个在线平台和 NAS 本地曲目，
    // 而底座原有的平台 SDK 链路对 NAS 曲目没有实现（会直接抛异常）。
    if (await _tryLoadGatewayLyric(music, token, logPrefix)) return;

    try {
      final lyricInfo = await _ref
          .read(musicApiProvider)
          .getLyric(musicInfo: music)
          .timeout(_lyricLoadTimeout);
      if (!identical(_requestToken, token)) return;
      state = state.withLoadedLyrics(
        info: lyricInfo,
        parsed: KaraokeLyricsParser.parse(lyricInfo),
      );
      _syncBluetoothMetadata(force: true);
    } on TimeoutException catch (e) {
      await AppLogger.write(
        'player',
        '$logPrefix timeout after ${_lyricLoadTimeout.inSeconds}s: $e',
      );
      if (!identical(_requestToken, token)) return;
      state = state.copyWith(lyricLoading: false);
    } catch (e) {
      await AppLogger.write('player', '$logPrefix failed: $e');
      if (!identical(_requestToken, token)) return;
      state = state.copyWith(lyricLoading: false);
    }
  }

  /// 走网关取歌词。返回 true 表示「已经处理完」（包括网关明确说没有歌词），
  /// 调用方不要再走平台 SDK；返回 false 只会发生在没配网关或网关出错时。
  ///
  /// 失败一律只记日志：歌词取不到不能影响播放，也不弹提示。
  Future<bool> _tryLoadGatewayLyric(
    MusicInfo music,
    Object token,
    String logPrefix,
  ) async {
    final client = _ref.read(gatewayClientProvider);
    if (client == null) return false;

    // NAS 曲目的歌词和封面都靠网关向 NAS 侧要：上游对 local 曲目会读内嵌
    // 标签或同名 .lrc，但只给 id 时某些版本匹配不上，和点播一样需要
    // name/artist/album/extra 一起带上。
    final rawExtra = music.raw['extra'];
    final extra = switch (rawExtra) {
      final Map<String, dynamic> value => value,
      final Map value => Map<String, dynamic>.from(value),
      _ => const <String, dynamic>{},
    };
    String? lrc;
    // NAS 曲目的歌词由上游现读文件（内嵌标签 / 同名 .lrc），大文件在慢盘上
    // 可能要好几秒，8 秒预算会先断在客户端这边。网关自己给上游 15 秒。
    final timeout = music.source == MusicSource.nas
        ? const Duration(seconds: 15)
        : _lyricLoadTimeout;
    try {
      lrc = await client
          .lyric(
            source: gatewaySourceCode(music.source),
            id: music.id,
            name: music.name,
            artist: music.singer,
            album: music.albumName,
            duration: gatewayDurationSeconds(music.interval),
            extra: extra.isEmpty ? null : extra,
          )
          .timeout(timeout);
    } catch (e) {
      await AppLogger.write('player', '$logPrefix gateway failed: $e');
      if (!identical(_requestToken, token)) return true;
      return false;
    }
    if (!identical(_requestToken, token)) return true;
    // 记一笔结果长度：歌词"没出来"时，能立刻分清是网关明确回了空、
    // 还是请求压根没发出去（日志里没有这行就是后者）。
    await AppLogger.write(
      'player',
      '$logPrefix gateway ok source=${gatewaySourceCode(music.source)} '
          'id=${music.id} chars=${lrc?.trim().length ?? 0}',
    );
    _applyLyricText(lrc);
    return true;
  }

  /// 把网关给的歌词文本塞进播放器状态。
  ///
  /// 时间轴 LRC 会被解析成滚动歌词；只有纯文本（没有 `[mm:ss]` 行首）时
  /// 解析结果为空，但原文仍留在 `lyricInfo` 里，歌词页会整段展示。
  /// 空串/null 表示这首歌确实没有歌词，明确清空，避免停在上一首的歌词上。
  void _applyLyricText(String? lrc) {
    final text = lrc?.trim() ?? '';
    if (text.isEmpty) {
      state = state.copyWith(
        lyricInfo: null,
        lyrics: const KaraokeLyrics([]),
        lyricLoading: false,
      );
      return;
    }
    final info = LyricInfo(lyric: text);
    state = state.withLoadedLyrics(
      info: info,
      parsed: KaraokeLyricsParser.parse(info),
    );
    _syncBluetoothMetadata(force: true);
  }

  Future<void> _beginAudioTransition(Object token, MediaItem item) async {
    _resetStallRecovery();
    _bufferingStopwatch?.stop();
    _bufferingStopwatch = null;
    _lastLoggedProcessingState = null;
    _lastLoggedPlaying = null;
    try {
      await _audioHandler.beginTrackTransition(
        item: item,
        queueIndex: _hasCurrentQueueTrack ? _queueIndex : null,
      );
      _bluetoothLyricMetadata.reset();
    } catch (e) {
      await AppLogger.write(
        'player',
        'pause before track transition failed: $e',
      );
    }
    if (!identical(_requestToken, token)) return;
  }

  void _endTransportSuppression(Object token) {
    if (identical(_transportSuppressionToken, token)) {
      _transportSuppressionToken = null;
    }
  }

  Future<EmbeddedAudioTags?> _readEmbeddedTagsForLocal(String path) async {
    try {
      return await Tagger.readEmbeddedTags(
        path,
      ).timeout(_embeddedTagReadTimeout);
    } on TimeoutException catch (e) {
      await AppLogger.write(
        'player',
        'embedded tag read timeout after '
            '${_embeddedTagReadTimeout.inSeconds}s: $e',
      );
      return null;
    } catch (e) {
      await AppLogger.write('player', 'embedded tag read failed: $e');
      return null;
    }
  }

  Future<void> replay() async {
    if (state.loading ||
        state.track == null ||
        _transportSuppressionToken != null) {
      return;
    }
    await _restartCurrentTrack();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    unawaited(
      AppLogger.write(
        'app-lifecycle',
        'state=${state.name} playing=${_audioHandler.playing} '
            'processing=${_audioHandler.processingState.name} '
            'positionMs=${_audioHandler.position.inMilliseconds}',
      ),
    );
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.resumed) {
      unawaited(AppLogger.logAndroidDiagnostics(state.name));
      // 切后台是锁屏卡片唯一会出现的那一刻，趁机采一次媒体会话状态。
      unawaited(AppLogger.logIosMediaSession(state.name));
      // 同时确认 Widget 扩展有没有被系统加载 —— 灵动岛不显示时这是最硬的判据。
      unawaited(AppLogger.logIosWidgetStatus(state.name));
      unawaited(AppLogger.flush());
    }
    if (state != AppLifecycleState.resumed) {
      _persistPositionCheckpoint();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _persistPositionCheckpoint();
    _positionCheckpointTimer?.cancel();
    _stallRecoveryTimer?.cancel();
    _cancelBufferedSeek();
    _audioHandler.unbindTransportCallbacks(this);
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    super.dispose();
  }
}

final playerControllerProvider =
    StateNotifierProvider<PlayerController, PlayerState>(PlayerController.new);
