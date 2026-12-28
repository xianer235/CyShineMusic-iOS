import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:bass_player/bass_player.dart' as bass;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/api/music_api.dart';
import 'package:cy_shine_music/core/gateway/gateway_client.dart';
import 'package:cy_shine_music/core/gateway/gateway_config.dart';
import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/models/enums.dart';
import 'package:cy_shine_music/core/models/lyric_info.dart';
import 'package:cy_shine_music/core/models/music_info.dart';
import 'package:cy_shine_music/core/models/music_url.dart';
import 'package:cy_shine_music/core/music_sources/music_source_models.dart';
import 'package:cy_shine_music/core/music_sources/music_source_runtime.dart';
import 'package:cy_shine_music/core/music_sources/music_url_resolver.dart';
import 'package:cy_shine_music/core/services/app_logger.dart';
import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/features/player/player_audio_handler.dart';
import 'package:cy_shine_music/features/player/player_controller.dart';
import 'package:cy_shine_music/features/downloads/download_history_entry.dart';
import 'package:cy_shine_music/features/player/player_session_snapshot.dart';
import 'package:cy_shine_music/features/player/player_session_store.dart';
import 'package:cy_shine_music/features/player/queue_item.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('player track keeps source quality sizes and canonical Hi-Res data', () {
    final music = MusicInfo(
      id: 'sized-song',
      name: 'Sized Song',
      singer: 'Singer',
      source: MusicSource.kw,
      interval: '03:00',
      meta: const MusicMeta(
        songId: 'sized-song',
        albumName: 'Album',
        qualitys: [
          QualityOption(type: Quality.flac24bit, size: '48.20 MB'),
          QualityOption(type: Quality.flac, size: '24.10 MB'),
        ],
        raw: {},
      ),
      raw: const {},
    );

    final track = PlayerTrack.fromMusic(
      music: music,
      quality: Quality.hires,
      url: 'https://audio.test/sized-song.flac',
      coverUrl: null,
      availableQualities: const [
        Quality.hires,
        Quality.flac24bit,
        Quality.flac,
        Quality.k320,
      ],
    );

    expect(track.availableQualities, [
      Quality.hires,
      Quality.flac,
      Quality.k320,
    ]);
    expect(track.availableQualityOptions[0].type, Quality.hires);
    expect(track.availableQualityOptions[0].size, '48.20 MB');
    expect(track.availableQualityOptions[1].size, '24.10 MB');
    expect(track.availableQualityOptions[2].size, isNull);
  });

  test(
    'audio load failure falls back without publishing an error state',
    () async {
      final harness = await _Harness.create(loadFailures: 1);
      addTearDown(harness.dispose);
      final errors = <String>[];
      final subscription = harness.container.listen<PlayerState>(
        playerControllerProvider,
        (_, next) {
          if (next.error != null) errors.add(next.error!);
        },
      );
      addTearDown(subscription.close);

      await harness.controller.playFromMusic(_music());
      final state = harness.container.read(playerControllerProvider);

      expect(harness.audio.loadedUris, [
        Uri.parse('https://audio.test/first.mp3'),
        Uri.parse('https://audio.test/second.mp3'),
      ]);
      expect(harness.resolver.attemptedIds, ['first', 'second']);
      expect(state.loading, isFalse);
      expect(state.error, isNull);
      expect(state.track?.remoteUrl, 'https://audio.test/second.mp3');
      expect(harness.audio.failTransitionCount, 0);
      expect(errors, isEmpty);
    },
  );

  test('NetEase system media artwork carries the required headers', () async {
    final harness = await _Harness.create(loadFailures: 0);
    addTearDown(harness.dispose);

    await harness.controller.playFromMusic(_neteaseMusic());

    final item = harness.audio.currentMediaItem;
    expect(
      item?.artUri.toString(),
      'https://p1.music.126.net/test/cover.jpg?param=500y500',
    );
    expect(item?.artHeaders, containsPair('Referer', 'https://music.163.com/'));
    expect(item?.artHeaders, contains('User-Agent'));
  });

  test('all source load failures publish only the final error state', () async {
    final harness = await _Harness.create(loadFailures: 2);
    addTearDown(harness.dispose);
    final errors = <String>[];
    final subscription = harness.container.listen<PlayerState>(
      playerControllerProvider,
      (_, next) {
        if (next.error != null) errors.add(next.error!);
      },
    );
    addTearDown(subscription.close);

    await harness.controller.playFromMusic(_music());
    final state = harness.container.read(playerControllerProvider);

    expect(harness.audio.loadedUris, hasLength(2));
    expect(state.loading, isFalse);
    expect(state.track, isNull);
    expect(state.error, contains('所有已启用音源均无法播放'));
    expect(harness.audio.failTransitionCount, 1);
    expect(errors, hasLength(1));
  });

  test(
    'auto-play-on-startup resumes the persisted track automatically',
    () async {
      final snapshot = PlayerSessionSnapshot(
        track: PersistedPlayerTrack(
          id: 'kw:song-1:remote',
          kindCode: PersistedPlayerTrack.remoteKindCode,
          title: 'Test Song',
          artist: 'Test Singer',
          album: 'Test Album',
          sourceLabel: MusicSource.kw.label,
          qualityLabel: Quality.k128.code,
        ),
        music: _music(),
        qualityCode: Quality.k128.code,
      );
      SharedPreferences.setMockInitialValues({
        'auto_play_on_startup': true,
        playerSessionSnapshotStorageKey: jsonEncode(snapshot.toJson()),
      });

      final harness = await _Harness.create(loadFailures: 0);
      addTearDown(harness.dispose);

      await _waitUntil(() => harness.audio.playCount == 1);
      expect(harness.audio.playing, isTrue);
      expect(harness.container.read(playerControllerProvider).track, isNotNull);
    },
  );

  test(
    'restored online session waits for the gateway config before resolving',
    () async {
      // 网关配置（令牌在钥匙串）是异步读出来的。冷启动恢复在线曲目时配置
      // 往往还没读完，不能因为 gatewayClientProvider 暂时是 null 就当成
      // 「没配网关」掉进 JS 音源分支，把恢复静默判失败。
      final snapshot = PlayerSessionSnapshot(
        track: PersistedPlayerTrack(
          id: 'kw:song-1:remote',
          kindCode: PersistedPlayerTrack.remoteKindCode,
          title: 'Test Song',
          artist: 'Test Singer',
          album: 'Test Album',
          sourceLabel: MusicSource.kw.label,
          qualityLabel: Quality.k128.code,
        ),
        music: _music(),
        qualityCode: Quality.k128.code,
      );
      SharedPreferences.setMockInitialValues({
        'auto_play_on_startup': true,
        playerSessionSnapshotStorageKey: jsonEncode(snapshot.toJson()),
      });
      final preferences = await SharedPreferences.getInstance();
      final audio = _FakeAudioHandler(loadFailures: 0);
      addTearDown(audio.disposeHandler);
      final configGate = Completer<GatewayConfig>();
      const config = GatewayConfig(
        baseUrl: 'http://gateway.test',
        token: 'test-token-1234',
      );
      final gateway = _GatewaySessionClient(config);
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          playerAudioHandlerProvider.overrideWithValue(audio),
          musicApiProvider.overrideWithValue(_FakeMusicApi()),
          gatewayConfigProvider.overrideWith(
            () => _DelayedGatewayConfigController(configGate.future),
          ),
          gatewayClientProvider.overrideWith((ref) {
            final loaded = ref.watch(gatewayConfigProvider).valueOrNull;
            return loaded == null || !loaded.isConfigured ? null : gateway;
          }),
        ],
      );
      addTearDown(container.dispose);

      container.read(playerControllerProvider);
      await pumpEventQueue(times: 20);
      expect(gateway.playAnyCalls, 0);
      expect(audio.loadedUris, isEmpty);

      configGate.complete(config);
      await _waitUntil(() => audio.playCount == 1);

      final state = container.read(playerControllerProvider);
      expect(gateway.playAnyCalls, 1);
      expect(state.track?.id, 'kw:song-1:remote');
      expect(state.loading, isFalse);
      expect(state.error, isNull);
      expect(audio.loadedUris, [
        Uri.parse('http://gateway.test/api/stream/test-token'),
      ]);
    },
  );

  test('a playback error retries only sources not already attempted', () async {
    final harness = await _Harness.create(loadFailures: 0);
    addTearDown(harness.dispose);

    await harness.controller.playFromMusic(_music());
    expect(
      harness.container.read(playerControllerProvider).track?.remoteUrl,
      'https://audio.test/first.mp3',
    );

    harness.audio.emitError(
      const bass.BassPlayerException(code: 1, message: 'stream failed'),
    );
    await _waitUntil(() => harness.audio.loadedUris.length == 2);
    final state = harness.container.read(playerControllerProvider);

    expect(harness.audio.loadedUris, [
      Uri.parse('https://audio.test/first.mp3'),
      Uri.parse('https://audio.test/second.mp3'),
    ]);
    expect(state.error, isNull);
    expect(state.track?.remoteUrl, 'https://audio.test/second.mp3');
  });

  test(
    'sleep timer pauses without losing the track or restarting a paused song',
    () async {
      final harness = await _Harness.create(loadFailures: 0);
      addTearDown(harness.dispose);
      await harness.controller.playFromMusic(_music());
      await harness.controller.seek(const Duration(seconds: 23));
      final track = harness.container.read(playerControllerProvider).track;

      await harness.controller.pauseForSleepTimer();
      expect(harness.audio.playing, isFalse);
      expect(harness.audio.position, const Duration(seconds: 23));
      expect(harness.container.read(playerControllerProvider).track, track);
      await harness.controller.pauseForSleepTimer();
      expect(harness.audio.playCount, 1);
      expect(harness.audio.playing, isFalse);

      await harness.controller.toggle();
      expect(harness.audio.playing, isTrue);
    },
  );

  test('sleep timer prevents a pending load from autoplaying', () async {
    final harness = await _Harness.create(loadFailures: 0);
    addTearDown(harness.dispose);
    final gate = Completer<void>();
    harness.audio.loadGate = gate;
    final loading = harness.controller.playFromMusic(_music());
    await _waitUntil(() => harness.audio.loadedUris.isNotEmpty);

    await harness.controller.pauseForSleepTimer();
    gate.complete();
    await loading;
    final state = harness.container.read(playerControllerProvider);
    expect(state.loading, isFalse);
    expect(state.track, isNotNull);
    expect(state.playing, isFalse);
    expect(harness.audio.playCount, 0);

    await harness.controller.toggle();
    expect(harness.audio.playCount, 1);
  });

  test(
    'sleep timer blocks late completion and errors until playback resumes',
    () async {
      final harness = await _Harness.create(loadFailures: 0);
      addTearDown(harness.dispose);
      await harness.controller.playFromMusic(_music());
      await harness.audio.setRepeatMode(AudioServiceRepeatMode.one);
      await harness.controller.pauseForSleepTimer();
      harness.audio.emitPlaybackState(bass.BassProcessingState.completed);
      harness.audio.emitError(
        const bass.BassPlayerException(code: 2, message: 'late error'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(harness.audio.playCount, 1);
      expect(harness.audio.loadedUris, hasLength(1));

      await harness.controller.toggle();
      harness.audio.emitPlaybackState(bass.BassProcessingState.buffering);
      harness.audio.emitPlaybackState(bass.BassProcessingState.ready);
      harness.audio.emitPlaybackState(bass.BassProcessingState.completed);
      await _waitUntil(() => harness.audio.playCount == 3);
    },
  );

  test(
    'sleep timer prevents an in-flight stall recovery from resuming',
    () async {
      final harness = await _Harness.create(
        loadFailures: 0,
        stallRecoveryDelay: const Duration(milliseconds: 20),
      );
      addTearDown(harness.dispose);
      await harness.controller.playFromMusic(_music());
      final gate = Completer<void>();
      harness.audio.pauseGate = gate;
      harness.audio.emitPlaybackState(bass.BassProcessingState.buffering);
      await _waitUntil(() => harness.audio.pauseCount == 1);
      harness.audio.pauseGate = null;
      await harness.controller.pauseForSleepTimer();
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(harness.audio.playCount, 1);
      expect(harness.audio.playing, isFalse);
    },
  );

  test('brief buffering resumes without watchdog interference', () async {
    final harness = await _Harness.create(
      loadFailures: 0,
      stallRecoveryDelay: const Duration(milliseconds: 40),
    );
    addTearDown(harness.dispose);

    await harness.controller.playFromMusic(_music());
    final logStart = AppLogger.recentMemoryLines.length;
    final playCount = harness.audio.playCount;
    harness.audio.emitPlaybackState(bass.BassProcessingState.buffering);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    harness.audio.emitPlaybackState(bass.BassProcessingState.ready);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(harness.audio.pauseCount, 0);
    expect(harness.audio.playCount, playCount);
    expect(
      harness.container.read(playerControllerProvider).processingState,
      PlayerProcessingState.ready,
    );
    final logs = AppLogger.recentMemoryLines.skip(logStart).join('\n');
    expect(logs, contains('[player-playback] buffering_start'));
    expect(logs, contains('[player-playback] buffering_end'));
    expect(logs, isNot(contains('https://audio.test')));
  });

  test(
    'prolonged buffering restarts once then resumes from a fallback',
    () async {
      final harness = await _Harness.create(
        loadFailures: 0,
        stallRecoveryDelay: const Duration(milliseconds: 10),
      );
      addTearDown(harness.dispose);

      await harness.controller.playFromMusic(_music());
      await harness.controller.seek(const Duration(seconds: 42));
      final playCount = harness.audio.playCount;

      harness.audio.emitPlaybackState(bass.BassProcessingState.buffering);
      await _waitUntil(
        () =>
            harness.audio.pauseCount == 1 &&
            harness.audio.playCount == playCount + 1,
      );

      harness.audio.emitPlaybackState(bass.BassProcessingState.buffering);
      await _waitUntil(
        () =>
            harness.audio.loadedUris.length == 2 &&
            harness.container.read(playerControllerProvider).track?.remoteUrl ==
                'https://audio.test/second.mp3',
      );

      expect(
        harness.audio.loadedUris.last,
        Uri.parse('https://audio.test/second.mp3'),
      );
      expect(harness.audio.seekPositions.last, const Duration(seconds: 42));
      expect(harness.container.read(playerControllerProvider).error, isNull);
    },
  );

  test('quality switch keeps position, lyrics, and paused state', () async {
    final harness = await _Harness.create(loadFailures: 0);
    addTearDown(harness.dispose);

    await harness.controller.playFromMusic(_music());
    await _waitUntil(
      () => harness.container.read(playerControllerProvider).lyricInfo != null,
    );
    await harness.controller.seek(const Duration(seconds: 42));
    final before = harness.container.read(playerControllerProvider);
    final lyricsBefore = before.lyrics;
    final lyricLoadsBefore = harness.api.lyricLoadCount;

    expect(before.playing, isFalse);
    expect(before.track?.availableQualities, contains(Quality.k320));
    expect(await harness.controller.switchQuality(Quality.k320), isTrue);

    final after = harness.container.read(playerControllerProvider);
    expect(after.track?.qualityLabel, Quality.k320.code);
    expect(after.position, const Duration(seconds: 42));
    expect(identical(after.lyrics, lyricsBefore), isTrue);
    expect(after.playing, isFalse);
    expect(harness.api.lyricLoadCount, lyricLoadsBefore);
    expect(harness.resolver.requestedQualities, [Quality.k128, Quality.k320]);
  });

  test('加载期拖动进度条先停在松手处，流就绪后再补跳', () async {
    final harness = await _Harness.create(
      loadFailures: 0,
      resolveDelay: const Duration(milliseconds: 150),
    );
    addTearDown(harness.dispose);

    final loading = harness.controller.playFromMusic(_music());
    await _waitUntil(
      () => harness.container.read(playerControllerProvider).loading,
    );

    await harness.controller.seek(const Duration(seconds: 77));

    expect(
      harness.container.read(playerControllerProvider).position,
      const Duration(seconds: 77),
      reason: '加载期拖动应先按目标位置显示，不能弹回起点',
    );
    expect(
      harness.audio.seekPositions,
      isEmpty,
      reason: '流还没就绪时不应该直接向 BASS 发 seek',
    );

    await loading;
    await _waitUntil(() => harness.audio.seekPositions.isNotEmpty);
    expect(harness.audio.seekPositions.last, const Duration(seconds: 77));
  });

  test('远端流还没缓冲到目标位置时，点歌词/拖进度条不丢跳转', () async {
    final harness = await _Harness.create(
      loadFailures: 0,
      bufferedSeekRetryInterval: const Duration(milliseconds: 10),
    );
    addTearDown(harness.dispose);
    await harness.controller.playFromMusic(_music());
    harness.audio.failSeekWithPositionError = true;

    await harness.controller.seek(const Duration(seconds: 90));

    expect(
      harness.container.read(playerControllerProvider).position,
      const Duration(seconds: 90),
      reason: '等缓冲期间界面要停在目标位置，不能先弹回旧进度',
    );
    expect(harness.audio.seekPositions, isEmpty);

    harness.audio.failSeekWithPositionError = false;
    await _waitUntil(
      () => harness.audio.seekPositions.contains(const Duration(seconds: 90)),
    );
    expect(
      harness.container.read(playerControllerProvider).position,
      const Duration(seconds: 90),
    );
  });

  test('等缓冲期间再次定位以最后一次目标为准', () async {
    final harness = await _Harness.create(
      loadFailures: 0,
      bufferedSeekRetryInterval: const Duration(milliseconds: 10),
    );
    addTearDown(harness.dispose);
    await harness.controller.playFromMusic(_music());
    harness.audio.failSeekWithPositionError = true;

    await harness.controller.seek(const Duration(seconds: 60));
    await harness.controller.seek(const Duration(seconds: 95));
    expect(
      harness.container.read(playerControllerProvider).position,
      const Duration(seconds: 95),
    );

    harness.audio.failSeekWithPositionError = false;
    await _waitUntil(() => harness.audio.seekPositions.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(harness.audio.seekPositions, [const Duration(seconds: 95)]);
    expect(
      harness.container.read(playerControllerProvider).position,
      const Duration(seconds: 95),
    );
  });

  test('缓冲一直追不上目标时，超时后回到真实播放位置', () async {
    final harness = await _Harness.create(
      loadFailures: 0,
      bufferedSeekRetryInterval: const Duration(milliseconds: 10),
      bufferedSeekTimeout: const Duration(milliseconds: 40),
    );
    addTearDown(harness.dispose);
    await harness.controller.playFromMusic(_music());
    harness.audio.failSeekWithPositionError = true;

    await harness.controller.seek(const Duration(seconds: 90));
    expect(
      harness.container.read(playerControllerProvider).position,
      const Duration(seconds: 90),
    );

    await _waitUntil(
      () =>
          harness.container.read(playerControllerProvider).position ==
          Duration.zero,
    );
    expect(harness.audio.seekPositions, isEmpty);
  });

  test(
    'quality switch succeeds even if restore seek fails with error 7',
    () async {
      final harness = await _Harness.create(loadFailures: 0);
      addTearDown(harness.dispose);

      await harness.controller.playFromMusic(_music());
      await _waitUntil(
        () =>
            harness.container.read(playerControllerProvider).lyricInfo != null,
      );
      await harness.controller.seek(const Duration(seconds: 42));
      expect(
        harness.container
            .read(playerControllerProvider)
            .track
            ?.availableQualities,
        contains(Quality.k320),
      );

      // Simulate seek error 7 on next seek (restore seek)
      harness.audio.failNextSeek = true;

      expect(await harness.controller.switchQuality(Quality.k320), isTrue);

      final after = harness.container.read(playerControllerProvider);
      expect(after.track?.qualityLabel, Quality.k320.code);
      expect(harness.resolver.requestedQualities, [Quality.k128, Quality.k320]);
    },
  );

  test('failed quality switch keeps the previous quality retryable', () async {
    final harness = await _Harness.create(loadFailures: 0);
    addTearDown(harness.dispose);

    await harness.controller.playFromMusic(_music());
    harness.resolver.failingQualities.add(Quality.k320);

    expect(await harness.controller.switchQuality(Quality.k320), isFalse);
    expect(
      harness.container.read(playerControllerProvider).track?.qualityLabel,
      Quality.k128.code,
    );

    expect(await harness.controller.switchQuality(Quality.k320), isFalse);
    expect(harness.resolver.requestedQualities, [
      Quality.k128,
      Quality.k320,
      Quality.k320,
    ]);
  });

  test('enqueue next stays next when shuffle mode is active', () async {
    final harness = await _Harness.create(loadFailures: 0);
    addTearDown(harness.dispose);
    final directory = await Directory.systemTemp.createTemp(
      'cyshine-player-shuffle-next-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final entries = <DownloadHistoryEntry>[];
    for (final id in ['current', 'other-a', 'other-b', 'forced-next']) {
      final file = File('${directory.path}${Platform.pathSeparator}$id.mp3');
      await file.writeAsBytes(const [0]);
      entries.add(_localEntry(id, file.path));
    }

    await harness.controller.playFromHistoryQueue(entries.first, entries);
    harness.controller.setPlaybackMode(PlayerPlaybackMode.shuffle);
    await harness.controller.enqueueNext(entries.last);
    await harness.controller.playNext();

    final state = harness.container.read(playerControllerProvider);
    expect(state.track?.localPath, entries.last.savedPath);
    expect(state.queue[state.queueIndex].id, 'forced-next:local');
  });

  test(
    'shuffle next enters an enqueued queue after standalone playback',
    () async {
      final harness = await _Harness.create(loadFailures: 0);
      addTearDown(harness.dispose);
      final directory = await Directory.systemTemp.createTemp(
        'cyshine-player-standalone-next-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File(
        '${directory.path}${Platform.pathSeparator}forced-next.mp3',
      );
      await file.writeAsBytes(const [0]);
      final next = _localEntry('forced-next', file.path);

      await harness.controller.playFromMusic(_music());
      harness.controller.setPlaybackMode(PlayerPlaybackMode.shuffle);
      await harness.controller.enqueueNext(next);
      await harness.controller.playNext();

      final state = harness.container.read(playerControllerProvider);
      expect(state.track?.localPath, next.savedPath);
      // 单曲播放现在也会建成一首的队列，插到下一首之后当前曲仍留在队列里（索引 0），
      // 所以插队那首落在索引 1，而不是旧实现里的 0（旧实现队列为空，插队后只有一项）。
      expect(state.queueIndex, 1);
    },
  );

  test('playlist queue expands without restarting the active track', () async {
    final harness = await _Harness.create(loadFailures: 0);
    addTearDown(harness.dispose);
    final directory = await Directory.systemTemp.createTemp(
      'cyshine-player-expand-queue-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final expanded = <DownloadHistoryEntry>[];
    for (var index = 1; index <= 5; index++) {
      final file = File(
        '${directory.path}${Platform.pathSeparator}track-$index.mp3',
      );
      await file.writeAsBytes(const [0]);
      expanded.add(_localEntry('track-$index', file.path));
    }
    final initial = expanded.take(3).toList(growable: false);

    await harness.controller.playFromPlaylistQueue(initial[1], initial);
    final before = harness.container.read(playerControllerProvider);
    final loadedBefore = harness.audio.loadedUris.length;

    expect(
      harness.controller.expandPlaylistQueue(
        expectedQueue: initial,
        expandedQueue: expanded,
      ),
      isTrue,
    );

    final after = harness.container.read(playerControllerProvider);
    expect(after.queue, hasLength(5));
    expect(after.queueIndex, 1);
    expect(after.queue[after.queueIndex].id, 'track-2:local');
    expect(after.track?.id, before.track?.id);
    expect(harness.audio.loadedUris, hasLength(loadedBefore));
  });

  test('playQueue keeps the whole list and stops at the last item', () async {
    final harness = await _Harness.create(loadFailures: 0);
    addTearDown(harness.dispose);
    final directory = await Directory.systemTemp.createTemp('cyshine-queue-');
    addTearDown(() => directory.delete(recursive: true));
    final entries = <DownloadHistoryEntry>[];
    for (final id in ['a', 'b', 'c', 'd']) {
      final file = File('${directory.path}${Platform.pathSeparator}$id.mp3');
      await file.writeAsBytes(const [0]);
      entries.add(_localEntry(id, file.path));
    }
    final items = [for (final entry in entries) QueueItem.fromHistory(entry)!];

    await harness.controller.playQueue(items, startIndex: 2, origin: '测试列表');

    var state = harness.container.read(playerControllerProvider);
    expect(state.queue, hasLength(4));
    expect(state.queueIndex, 2);
    expect(state.track?.localPath, entries[2].savedPath);
    expect(state.canPlayNext, isTrue);

    await harness.controller.playNext();
    state = harness.container.read(playerControllerProvider);
    expect(state.queueIndex, 3);
    // 顺序播放到队尾就不再有下一首，不回绕
    expect(state.canPlayNext, isFalse);

    await harness.controller.playNext();
    state = harness.container.read(playerControllerProvider);
    expect(state.queueIndex, 3);
  });

  test('previous restarts the track once playback passed three seconds', () async {
    final harness = await _Harness.create(loadFailures: 0);
    addTearDown(harness.dispose);
    final directory = await Directory.systemTemp.createTemp('cyshine-prev-');
    addTearDown(() => directory.delete(recursive: true));
    final entries = <DownloadHistoryEntry>[];
    for (final id in ['one', 'two', 'three']) {
      final file = File('${directory.path}${Platform.pathSeparator}$id.mp3');
      await file.writeAsBytes(const [0]);
      entries.add(_localEntry(id, file.path));
    }
    final items = [for (final entry in entries) QueueItem.fromHistory(entry)!];

    await harness.controller.playQueue(items, startIndex: 1);

    // 只播 1 秒：上一首应该真的切到上一项
    await harness.controller.seek(const Duration(seconds: 1));
    await harness.controller.playPrevious();
    var state = harness.container.read(playerControllerProvider);
    expect(state.queueIndex, 0);

    // 播过 3 秒：上一首应该回到本曲开头，而不是跳到队列上一项
    await harness.controller.seek(const Duration(seconds: 5));
    await harness.controller.playPrevious();
    state = harness.container.read(playerControllerProvider);
    expect(state.queueIndex, 0);
    expect(state.position, Duration.zero);
  });

  test('duplicate tracks stay in the queue and remain reachable', () async {
    final harness = await _Harness.create(loadFailures: 0);
    addTearDown(harness.dispose);
    final directory = await Directory.systemTemp.createTemp('cyshine-dup-');
    addTearDown(() => directory.delete(recursive: true));
    final first = File('${directory.path}${Platform.pathSeparator}a.mp3');
    final second = File('${directory.path}${Platform.pathSeparator}b.mp3');
    await first.writeAsBytes(const [0]);
    await second.writeAsBytes(const [0]);
    final items = [
      QueueItem.fromHistory(_localEntry('a', first.path))!,
      QueueItem.fromHistory(_localEntry('b', second.path))!,
      // 同一首歌在队列里再出现一次，必须保留
      QueueItem.fromHistory(_localEntry('a', first.path))!,
    ];

    await harness.controller.playQueue(items, startIndex: 0);

    var state = harness.container.read(playerControllerProvider);
    expect(state.queue, hasLength(3));

    await harness.controller.playNext();
    state = harness.container.read(playerControllerProvider);
    expect(state.queueIndex, 1);

    await harness.controller.playNext();
    state = harness.container.read(playerControllerProvider);
    expect(state.queueIndex, 2);
    expect(state.track?.localPath, first.path);
  });

  test('加载下一首期间仍可切歌，多次点击以最后一次为准', () async {
    final harness = await _Harness.create(
      loadFailures: 0,
      resolveDelay: const Duration(milliseconds: 80),
    );
    addTearDown(harness.dispose);
    final items = [
      QueueItem.fromMusic(_music())!,
      QueueItem.fromMusic(_numberedMusic('song-2'))!,
      QueueItem.fromMusic(_numberedMusic('song-3'))!,
    ];

    final firstPlay = harness.controller.playQueue(items, startIndex: 0);
    await _waitUntil(
      () => harness.container.read(playerControllerProvider).loading,
    );
    // 第一首还在解析直链，立刻点第三首：旧请求必须作废，不能等它晚到后抢播。
    await harness.controller.playQueueItem(2);
    await firstPlay;
    await _waitUntil(
      () => !harness.container.read(playerControllerProvider).loading,
    );

    final state = harness.container.read(playerControllerProvider);
    expect(state.queueIndex, 2);
    expect(state.track?.id, 'kw:song-3:remote');
    expect(state.error, isNull);
    expect(harness.audio.playCount, 1);
  });
}

MusicInfo _numberedMusic(String id) {
  return MusicInfo(
    id: id,
    name: id,
    singer: 'Test Singer',
    source: MusicSource.kw,
    interval: '03:00',
    meta: MusicMeta(
      songId: id,
      albumName: 'Test Album',
      qualitys: const [QualityOption(type: Quality.k128)],
      raw: const {},
    ),
    raw: const {},
  );
}

class _Harness {
  _Harness({
    required this.container,
    required this.audio,
    required this.resolver,
    required this.api,
  });

  final ProviderContainer container;
  final _FakeAudioHandler audio;
  final _ScriptedResolver resolver;
  final _FakeMusicApi api;

  PlayerController get controller =>
      container.read(playerControllerProvider.notifier);

  static Future<_Harness> create({
    required int loadFailures,
    Duration stallRecoveryDelay = const Duration(seconds: 12),
    Duration resolveDelay = Duration.zero,
    Duration bufferedSeekRetryInterval = const Duration(milliseconds: 150),
    Duration bufferedSeekTimeout = const Duration(seconds: 15),
  }) async {
    final preferences = await SharedPreferences.getInstance();
    final audio = _FakeAudioHandler(loadFailures: loadFailures);
    final resolver = _ScriptedResolver(
      [_record('first'), _record('second')],
      resolveDelay: resolveDelay,
    );
    final api = _FakeMusicApi();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        playerAudioHandlerProvider.overrideWithValue(audio),
        musicUrlResolverProvider.overrideWithValue(resolver),
        musicApiProvider.overrideWithValue(api),
        playbackStallRecoveryDelayProvider.overrideWithValue(
          stallRecoveryDelay,
        ),
        bufferedSeekRetryIntervalProvider.overrideWithValue(
          bufferedSeekRetryInterval,
        ),
        bufferedSeekTimeoutProvider.overrideWithValue(bufferedSeekTimeout),
      ],
    );
    container.read(playerControllerProvider);
    return _Harness(
      container: container,
      audio: audio,
      resolver: resolver,
      api: api,
    );
  }

  Future<void> dispose() async {
    container.dispose();
    await audio.disposeHandler();
  }
}

class _ScriptedResolver implements MusicUrlResolver {
  _ScriptedResolver(this.sources, {this.resolveDelay = Duration.zero});

  final List<MusicSourceRecord> sources;

  /// 用来把「加载中」这个窗口拉长，便于测试加载期拖动进度条的行为。
  final Duration resolveDelay;
  final List<String> attemptedIds = [];
  final List<Quality> requestedQualities = [];
  final Set<Quality> failingQualities = {};

  @override
  Future<Quality> highestQualityFor(MusicInfo music) async => Quality.k128;

  @override
  Future<MusicUrl> resolve({
    required MusicInfo music,
    required Quality quality,
  }) async {
    final result = await useFirstAvailable<MusicUrl>(
      music: music,
      quality: quality,
      use: (_, url) async => url,
    );
    return result.value;
  }

  @override
  Future<MusicSourceFallbackResult<T>> useFirstAvailable<T>({
    required MusicInfo music,
    required Quality quality,
    required MusicSourceUrlConsumer<T> use,
    Set<String> excludedSourceIds = const <String>{},
    bool Function()? isCancelled,
    bool Function(Object error)? shouldFallbackOnConsumerError,
  }) async {
    requestedQualities.add(quality);
    if (resolveDelay > Duration.zero) {
      await Future<void>.delayed(resolveDelay);
    }
    final failures = <MusicSourceAttemptFailure>[];
    final attempted = <String>[];
    for (final source in sources) {
      if (excludedSourceIds.contains(source.id)) continue;
      if (isCancelled?.call() ?? false) {
        throw const MusicSourceFallbackCancelledException();
      }
      attempted.add(source.id);
      attemptedIds.add(source.id);
      try {
        if (failingQualities.contains(quality)) {
          throw const MusicSourceRuntimeException('quality unavailable');
        }
        final url = MusicUrl(
          url: 'https://audio.test/${source.id}.mp3',
          type: quality,
        );
        final value = await use(source, url);
        return MusicSourceFallbackResult(
          source: source,
          value: value,
          attemptedSourceIds: List.unmodifiable(attempted),
        );
      } on MusicSourceFallbackCancelledException {
        rethrow;
      } catch (error) {
        failures.add(MusicSourceAttemptFailure(source: source, error: error));
      }
    }
    if (failures.isEmpty) {
      throw const MusicSourceRuntimeException('没有更多可用的备用音源');
    }
    throw MusicSourceFallbackException(failures);
  }
}

class _FakeAudioHandler extends PlayerAudioHandler {
  _FakeAudioHandler({required this.loadFailures});

  final int loadFailures;
  final List<Uri> loadedUris = [];
  final StreamController<bass.BassPlayerException> _errors =
      StreamController<bass.BassPlayerException>.broadcast(sync: true);
  final StreamController<bass.BassPlaybackSnapshot> _states =
      StreamController<bass.BassPlaybackSnapshot>.broadcast(sync: true);
  int failTransitionCount = 0;
  int playCount = 0;
  int pauseCount = 0;
  Completer<void>? loadGate;
  Completer<void>? pauseGate;
  bool failNextSeek = false;
  bool failSeekWithPositionError = false;
  final List<Duration> seekPositions = [];
  Duration? _duration;
  Duration _position = Duration.zero;
  bool _playing = false;
  bass.BassProcessingState _processingState = bass.BassProcessingState.idle;

  @override
  Stream<Duration> get positionStream => const Stream<Duration>.empty();

  @override
  Stream<Duration?> get durationStream => const Stream<Duration?>.empty();

  @override
  Stream<bass.BassPlaybackSnapshot> get playerStateStream => _states.stream;

  @override
  Stream<bass.BassPlayerException> get errorStream => _errors.stream;

  @override
  Duration get position => _position;

  @override
  Duration? get duration => _duration;

  @override
  bool get playing => _playing;

  @override
  bass.BassProcessingState get processingState => _processingState;

  @override
  Future<void> beginTrackTransition({
    required MediaItem item,
    int? queueIndex,
  }) async {
    _playing = false;
    _processingState = bass.BassProcessingState.loading;
  }

  @override
  Future<Duration?> load({
    required MediaItem item,
    required Uri sourceUri,
    int? queueIndex,
  }) async {
    loadedUris.add(sourceUri);
    await loadGate?.future;
    if (loadedUris.length <= loadFailures) {
      throw const bass.BassPlayerException(code: 1, message: 'load failed');
    }
    _duration = const Duration(minutes: 3);
    _processingState = bass.BassProcessingState.ready;
    return _duration;
  }

  @override
  Future<void> play() async {
    playCount++;
    _playing = true;
    _processingState = bass.BassProcessingState.ready;
  }

  @override
  Future<void> pause() async {
    pauseCount++;
    await pauseGate?.future;
    _playing = false;
    _processingState = bass.BassProcessingState.ready;
  }

  @override
  Future<void> seek(Duration position) async {
    if (failNextSeek) {
      failNextSeek = false;
      throw const bass.BassPlayerException(
        code: 7,
        message: 'position is not seekable',
      );
    }
    if (failSeekWithPositionError) {
      throw const bass.BassPlayerException(
        code: 7,
        message: 'invalid position',
      );
    }
    _position = position;
    seekPositions.add(position);
  }

  @override
  void failTrackTransition(Object error) {
    failTransitionCount++;
  }

  void emitError(bass.BassPlayerException error) => _errors.add(error);

  void emitPlaybackState(bass.BassProcessingState processingState) {
    _processingState = processingState;
    _states.add(
      bass.BassPlaybackSnapshot(
        playing: _playing,
        processingState: processingState,
        position: _position,
        bufferedPosition: _position,
        duration: _duration,
      ),
    );
  }

  @override
  Future<void> disposeHandler() async {
    await _errors.close();
    await _states.close();
    await super.disposeHandler();
  }
}

class _FakeMusicApi extends MusicApi {
  int lyricLoadCount = 0;

  @override
  Future<LyricInfo> getLyric({required MusicInfo musicInfo}) async {
    lyricLoadCount++;
    return const LyricInfo(lyric: '[00:01.000]Test lyric');
  }

  @override
  Future<String?> getPicUrl({
    required MusicInfo musicInfo,
    bool preferCached = true,
  }) async => null;
}

/// 配置读盘还没完成的网关配置 provider（模拟钥匙串异步读取）。
class _DelayedGatewayConfigController extends GatewayConfigController {
  _DelayedGatewayConfigController(this._configFuture);

  final Future<GatewayConfig> _configFuture;

  @override
  Future<GatewayConfig> build() => _configFuture;
}

/// 只实现恢复在线曲目要用到的两个接口的假网关。
class _GatewaySessionClient implements GatewayClient {
  _GatewaySessionClient(this.config);

  @override
  final GatewayConfig config;

  int playAnyCalls = 0;

  @override
  String get baseUrl => config.baseUrl;

  @override
  Map<String, String> get imageHeaders => const <String, String>{};

  @override
  Future<GatewayPlayInfo> playAny({
    required String source,
    required String id,
    String? name,
    String? artist,
    String? album,
    int? duration,
    Map<String, dynamic>? extra,
    bool autoSave = false,
  }) async {
    playAnyCalls++;
    return GatewayPlayInfo(
      path: '/api/stream/test-token',
      url: '${config.baseUrl}/api/stream/test-token',
      bitrate: '',
      previewOnly: false,
      switchedFrom: '',
    );
  }

  @override
  Future<String?> lyric({
    required String source,
    required String id,
    String? name,
    String? artist,
    String? album,
    int? duration,
    Map<String, dynamic>? extra,
  }) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试里没有实现 ${invocation.memberName}');
}

Future<void> _waitUntil(bool Function() predicate) async {
  for (var attempt = 0; attempt < 50; attempt++) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('condition was not reached');
}

MusicSourceRecord _record(String id) {
  return MusicSourceRecord(
    id: id,
    name: id,
    description: '',
    author: 'test',
    homepage: '',
    version: '1',
    origin: 'test',
    importedAt: DateTime.utc(2026, 7, 31),
    updatedAt: DateTime.utc(2026, 7, 31),
    capabilities: const {
      MusicSource.kw: [Quality.k320, Quality.k128],
    },
  );
}

MusicInfo _music() {
  return MusicInfo(
    id: 'song-1',
    name: 'Test Song',
    singer: 'Test Singer',
    source: MusicSource.kw,
    interval: '03:00',
    meta: const MusicMeta(
      songId: 'song-1',
      albumName: 'Test Album',
      qualitys: [QualityOption(type: Quality.k128)],
      raw: {},
    ),
    raw: const {},
  );
}

MusicInfo _neteaseMusic() {
  return MusicInfo(
    id: 'netease-song',
    name: 'NetEase Song',
    singer: 'Test Singer',
    source: MusicSource.wy,
    interval: '03:00',
    meta: const MusicMeta(
      songId: 'netease-song',
      albumName: 'Test Album',
      picUrl: 'http://p1.music.126.net/test/cover.jpg',
      qualitys: [QualityOption(type: Quality.k128)],
      raw: {},
    ),
    raw: const {},
  );
}

DownloadHistoryEntry _localEntry(String id, String path) {
  return DownloadHistoryEntry(
    id: id,
    musicId: id,
    name: id,
    singer: 'Test Singer',
    albumName: 'Test Album',
    sourceCode: MusicSource.kw.code,
    qualityCode: Quality.k128.code,
    status: DownloadHistoryStatus.completed,
    createdAt: DateTime.utc(2026, 8, 4),
    savedPath: path,
  );
}
