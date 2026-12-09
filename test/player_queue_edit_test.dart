import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:bass_player/bass_player.dart' as bass;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/models/enums.dart';
import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/features/player/player_audio_handler.dart';
import 'package:cy_shine_music/features/player/player_controller.dart';
import 'package:cy_shine_music/features/player/queue_item.dart';
import 'package:cy_shine_music/features/player/widgets/playback_queue_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('移动后索引跟着同一首歌走，而不是指向另一首', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final items = await _queueItems(['a', 'b', 'c', 'd']);

    await harness.controller.playQueue(items, startIndex: 1);
    expect(harness.state.queueIndex, 1);
    expect(harness.state.queue[harness.state.queueIndex].id, 'b:local');

    // 把正在播的这首往后拖两格：a, c, d, b
    harness.controller.moveQueueItem(1, 3);
    var state = harness.state;
    expect(state.queue.map((item) => item.id), [
      'a:local',
      'c:local',
      'd:local',
      'b:local',
    ]);
    expect(state.queueIndex, 3);
    expect(state.queue[state.queueIndex].id, 'b:local');
    expect(state.track?.id, 'b:local');

    // 再把排在当前项前面的 d 拖到队首：d, a, c, b，当前项索引要右移
    harness.controller.moveQueueItem(2, 0);
    state = harness.state;
    expect(state.queue.map((item) => item.id), [
      'd:local',
      'a:local',
      'c:local',
      'b:local',
    ]);
    expect(state.queue[state.queueIndex].id, 'b:local');

    // 再把当前项前面的项拖到它后面：a, c, b, d，当前项索引要左移
    harness.controller.moveQueueItem(0, 3);
    state = harness.state;
    expect(state.queue.map((item) => item.id), [
      'a:local',
      'c:local',
      'b:local',
      'd:local',
    ]);
    expect(state.queueIndex, 2);
    expect(state.queue[state.queueIndex].id, 'b:local');
    expect(state.track?.id, 'b:local');
  });

  test('删除非当前项不会切歌，索引保持指向同一首', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final items = await _queueItems(['a', 'b', 'c', 'd']);

    await harness.controller.playQueue(items, startIndex: 2);
    final loadedBefore = harness.audio.loadedUris.length;

    // 删当前项之前的一首：c 从 2 挪到 1
    expect(harness.controller.removeQueueItemAt(0), isTrue);
    var state = harness.state;
    expect(state.queue.map((item) => item.id), [
      'b:local',
      'c:local',
      'd:local',
    ]);
    expect(state.queueIndex, 1);
    expect(state.queue[state.queueIndex].id, 'c:local');
    expect(state.track?.id, 'c:local');

    // 删当前项之后的一首：索引不变
    expect(harness.controller.removeQueueItemAt(2), isTrue);
    state = harness.state;
    expect(state.queue.map((item) => item.id), ['b:local', 'c:local']);
    expect(state.queueIndex, 1);
    expect(state.queue[state.queueIndex].id, 'c:local');

    // 编辑队列不该触发重新加载
    expect(harness.audio.loadedUris, hasLength(loadedBefore));
  });

  test('删除正在播放的那一项会被拒绝', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final items = await _queueItems(['a', 'b', 'c']);

    await harness.controller.playQueue(items, startIndex: 1);

    expect(harness.controller.removeQueueItemAt(1), isFalse);
    final state = harness.state;
    expect(state.queue, hasLength(3));
    expect(state.queueIndex, 1);
    expect(state.queue[state.queueIndex].id, 'b:local');
    expect(state.track?.id, 'b:local');
  });

  test('清空队列后只剩当前播放的那首，并停在它上面', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final items = await _queueItems(['a', 'b', 'c', 'd']);

    await harness.controller.playQueue(items, startIndex: 2);

    harness.controller.clearPlaybackQueue();
    final state = harness.state;
    expect(state.queue, hasLength(1));
    expect(state.queueIndex, 0);
    expect(state.queue.first.id, 'c:local');
    expect(state.track?.id, 'c:local');
    expect(state.canPlayNext, isFalse);
  });

  test('随机模式下重排不改变正在播放的歌', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final items = await _queueItems(['a', 'b', 'c', 'd', 'e']);

    await harness.controller.playQueue(items, startIndex: 2);
    harness.controller.setPlaybackMode(PlayerPlaybackMode.shuffle);
    expect(harness.state.playbackMode, PlayerPlaybackMode.shuffle);

    harness.controller.moveQueueItem(0, 4);
    final state = harness.state;
    expect(state.queueIndex, 1);
    expect(state.queue[state.queueIndex].id, 'c:local');
    expect(state.track?.id, 'c:local');
    // 随机模式在末尾会重新洗牌，所以永远还有下一首
    expect(state.canPlayNext, isTrue);
  });

  test('「下一首播放」插到当前曲之后，并在随机模式下紧跟当前曲', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final items = await _queueItems(['a', 'b', 'c']);
    final extra = (await _queueItems(['extra'])).single;

    await harness.controller.playQueue(items, startIndex: 0);
    harness.controller.setPlaybackMode(PlayerPlaybackMode.shuffle);
    harness.controller.enqueueNextItem(extra);

    var state = harness.state;
    expect(state.queue, hasLength(4));
    expect(state.queue[state.queueIndex].id, 'a:local');
    expect(state.queue[1].id, 'extra:local');

    await harness.controller.playNext();
    state = harness.state;
    expect(state.queue[state.queueIndex].id, 'extra:local');
    expect(state.track?.id, 'extra:local');
  });

  test('「加入播放队列」接到队尾，不影响当前曲', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final items = await _queueItems(['a', 'b', 'c']);
    final extra = (await _queueItems(['extra'])).single;

    await harness.controller.playQueue(items, startIndex: 0);
    await harness.controller.enqueueLastItem(extra);

    var state = harness.state;
    expect(state.queue.map((item) => item.id), [
      'a:local',
      'b:local',
      'c:local',
      'extra:local',
    ]);
    expect(state.queueIndex, 0);
    expect(state.queue[state.queueIndex].id, 'a:local');
    expect(state.track?.id, 'a:local');

    // 新歌排在最后：下一首仍是原来队列里的第二首。
    await harness.controller.playNext();
    state = harness.state;
    expect(state.queue[state.queueIndex].id, 'b:local');
  });

  test('队列为空时加入播放队列直接起播', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final extra = (await _queueItems(['extra'])).single;

    await harness.controller.enqueueLastItem(extra);

    final state = harness.state;
    expect(state.queue.map((item) => item.id), ['extra:local']);
    expect(state.queueIndex, 0);
    expect(state.track?.id, 'extra:local');
  });

  testWidgets('队列面板：左滑删除、清空确认都能走通', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final preferences = await SharedPreferences.getInstance();
    final audio = _FakeAudioHandler();
    addTearDown(audio.disposeHandler);
    final items = await _queueItems(['a', 'b', 'c', 'd']);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          playerAudioHandlerProvider.overrideWithValue(audio),
        ],
        child: const MaterialApp(home: Scaffold(body: SizedBox.expand())),
      ),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(Scaffold)),
    );
    final controller = container.read(playerControllerProvider.notifier);
    // 本地曲目开播时会在后台读内嵌标签（8 秒超时）。widget test 的时间是假的，
    // 必须把时钟推过去，否则这个 await 永远等不到结果。
    final startFuture = controller.playQueue(items, startIndex: 1);
    await tester.pump();
    await tester.pump(const Duration(seconds: 9));
    // 标签读取最终走的是真实 IO，假时钟推不动它，要借 runAsync 把它等完，
    // 否则这个 future 会在测试结束、controller 已 dispose 之后才恢复。
    await tester.runAsync(() => startFuture);
    await tester.pump();

    final sheetFuture = showPlaybackQueueSheet(
      tester.element(find.byType(Scaffold)),
    );
    // 底部弹层与正在播放动画都在跑，不能用 pumpAndSettle。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byKey(const ValueKey('playback-queue-list')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('playback-queue-entry-1')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    // 每一行都有行内菜单入口（当前项的菜单里没有「从队列移除」由 controller
    // 的不变量保证，见上面的单元测试）。
    expect(find.byIcon(Icons.more_vert_rounded), findsNWidgets(4));

    // 左滑非当前项 → 移除
    await tester.drag(
      find.byKey(const ValueKey('playback-queue-entry-3')),
      const Offset(-160, 0),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('移除'), findsOneWidget);
    await tester.tap(find.text('移除'));
    await tester.pump(const Duration(milliseconds: 300));
    final afterRemove = container.read(playerControllerProvider);
    expect(afterRemove.queue, hasLength(3));
    expect(afterRemove.queue[afterRemove.queueIndex].id, 'b:local');

    // 清空：确认后只剩当前这首
    await tester.tap(find.text('清空'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('清空播放列表'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '清空'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(container.read(playerControllerProvider).queue, hasLength(1));
    expect(container.read(playerControllerProvider).queue.first.id, 'b:local');
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('关闭播放列表'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await sheetFuture;
  });
}

class _Harness {
  _Harness({required this.container, required this.audio});

  final ProviderContainer container;
  final _FakeAudioHandler audio;

  PlayerController get controller =>
      container.read(playerControllerProvider.notifier);

  PlayerState get state => container.read(playerControllerProvider);

  static Future<_Harness> create() async {
    final preferences = await SharedPreferences.getInstance();
    final audio = _FakeAudioHandler();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        playerAudioHandlerProvider.overrideWithValue(audio),
      ],
    );
    container.read(playerControllerProvider);
    return _Harness(container: container, audio: audio);
  }

  Future<void> dispose() async {
    container.dispose();
    await audio.disposeHandler();
  }
}

/// 造一批真实存在的临时文件：本地队列项要求路径非空，播放路径还会 stat 文件。
///
/// 用同步 IO：widget test 的假时钟不会推进真实的异步 IO，await 会永远等下去。
Future<List<QueueItem>> _queueItems(List<String> ids) async {
  final directory = Directory.systemTemp.createTempSync('cyshine-queue-edit-');
  addTearDown(() => directory.deleteSync(recursive: true));
  final items = <QueueItem>[];
  for (final id in ids) {
    final file = File('${directory.path}${Platform.pathSeparator}$id.mp3');
    file.writeAsBytesSync(const [0]);
    items.add(
      QueueItem(
        id: '$id:local',
        kind: QueueItemKind.localFile,
        title: id,
        artist: 'Test Singer',
        album: 'Test Album',
        sourceLabel: 'Test Source',
        qualityCode: Quality.k320.code,
        localPath: file.path,
      ),
    );
  }
  return items;
}

class _FakeAudioHandler extends PlayerAudioHandler {
  final List<Uri> loadedUris = [];
  Duration? _duration;
  Duration _position = Duration.zero;
  bool _playing = false;
  bass.BassProcessingState _processingState = bass.BassProcessingState.idle;

  @override
  Stream<Duration> get positionStream => const Stream<Duration>.empty();

  @override
  Stream<Duration?> get durationStream => const Stream<Duration?>.empty();

  @override
  Stream<bass.BassPlaybackSnapshot> get playerStateStream =>
      const Stream<bass.BassPlaybackSnapshot>.empty();

  @override
  Stream<bass.BassPlayerException> get errorStream =>
      const Stream<bass.BassPlayerException>.empty();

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
    _duration = const Duration(minutes: 3);
    _processingState = bass.BassProcessingState.ready;
    return _duration;
  }

  @override
  Future<void> play() async {
    _playing = true;
    _processingState = bass.BassProcessingState.ready;
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _processingState = bass.BassProcessingState.ready;
  }

  @override
  Future<void> seek(Duration position) async {
    _position = position;
  }

  @override
  void failTrackTransition(Object error) {}

  @override
  Future<void> disposeHandler() async {
    await super.disposeHandler();
  }
}
