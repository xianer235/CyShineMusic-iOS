import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/features/player/player_audio_handler.dart';
import 'package:cy_shine_music/features/player/player_controller.dart';
import 'package:cy_shine_music/features/shell/widgets/mini_player_progress.dart';

/// 悬浮播放条（压在菜单上方那条）的进度线。
///
/// 这条进度线是「显示 + 横向拖动跳转」二合一：播放页有标准 Slider，
/// 迷你条只有 3pt 细线，放不下滑块但必须能拖。用例覆盖两件事：
/// 1. 进度按 duration 换算后真的画出来了（以前只有一条淡水轨）；
/// 2. 在细线上横向拖动会 seek，且**不会**触发整条播放条的滑动切歌。

const _track = PlayerTrack(
  id: 'mini-progress-test',
  kind: PlayerTrackKind.localFile,
  title: '进度测试',
  artist: '测试歌手',
  album: '测试专辑',
  sourceLabel: '本地',
  qualityLabel: 'flac',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('progress line renders the played fraction', (tester) async {
    await _pumpBar(tester, position: const Duration(seconds: 30));
    // 30s / 120s = 25%。填充条宽度应是轨道宽度的四分之一。
    final rail = tester.getSize(find.byKey(const ValueKey('progress-rail')));
    final fill = tester.getSize(find.byKey(const ValueKey('progress-fill')));
    expect(fill.width / rail.width, closeTo(0.25, 0.01));
  });

  testWidgets('dragging the line seeks, dragging elsewhere does not', (
    tester,
  ) async {
    final harness = await _pumpBar(tester, position: const Duration(seconds: 30));
    final bar = find.byType(MiniPlayerProgressBar);
    final rect = tester.getRect(bar);

    // 从进度线所在的下缘往右拖：目标是 75% 附近。
    final start = Offset(rect.left + rect.width * 0.25, rect.bottom - 3);
    final gesture = await tester.startGesture(start);
    await gesture.moveBy(const Offset(40, 0));
    await gesture.moveBy(Offset(rect.width * 0.4, 0));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(harness.controller.seeks, hasLength(1));
    final target = harness.controller.seeks.single;
    expect(target.inSeconds, greaterThan(30));
    expect(target, lessThanOrEqualTo(const Duration(minutes: 2)));
    // 拖动进度不能被当成"滑动切歌"。
    expect(harness.controller.nextCalls, 0);
    expect(harness.controller.previousCalls, 0);
  });

  testWidgets('tap on the line does not seek or open the player', (
    tester,
  ) async {
    // 只注册横向拖动：轻点必须冒泡给父级（父级负责打开播放页）。
    // 这里用一个带 onTap 的父级验证冒泡仍然成立。
    final taps = <int>[];
    final harness = await _pumpBar(
      tester,
      position: const Duration(seconds: 30),
      onParentTap: () => taps.add(1),
    );
    await tester.tap(
      find.byType(MiniPlayerProgressBar),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
    expect(taps, hasLength(1));
    expect(harness.controller.seeks, isEmpty);
  });

  testWidgets('loading and unknown duration disable scrubbing', (tester) async {
    final harness = await _pumpBar(
      tester,
      position: Duration.zero,
      duration: Duration.zero,
      loading: true,
    );
    final rect = tester.getRect(find.byType(MiniPlayerProgressBar));
    final gesture = await tester.startGesture(
      Offset(rect.left + 20, rect.bottom - 3),
    );
    await gesture.moveBy(const Offset(120, 0));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(harness.controller.seeks, isEmpty);
  });

  testWidgets('scrubEnabled=false passes the swipe back to the parent', (
    tester,
  ) async {
    // 收起成小胶囊时的防误触：底部这条热区不再 seek，横向滑动整条播放条
    // 交给父级做「左右滑切歌」。
    final harness = await _pumpBar(
      tester,
      position: const Duration(seconds: 30),
      scrubEnabled: false,
    );
    final rect = tester.getRect(find.byType(MiniPlayerProgressBar));
    final gesture = await tester.startGesture(
      Offset(rect.left + rect.width * 0.25, rect.bottom - 3),
    );
    await gesture.moveBy(const Offset(60, 0));
    await gesture.moveBy(const Offset(60, 0));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(harness.controller.seeks, isEmpty);
    expect(harness.controller.nextCalls, 1);
  });
}

Future<_Harness> _pumpBar(
  WidgetTester tester, {
  required Duration position,
  Duration duration = const Duration(minutes: 2),
  bool loading = false,
  bool scrubEnabled = true,
  VoidCallback? onParentTap,
}) async {
  final prefs = await SharedPreferences.getInstance();
  final audioHandler = PlayerAudioHandler();
  late _SeekRecordingController controller;
  addTearDown(() => unawaited(audioHandler.disposeHandler()));

  final state = PlayerState(
    track: _track,
    playing: true,
    position: position,
    duration: duration,
    loading: loading,
    canPlayPrevious: true,
    canPlayNext: true,
  );

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        playerAudioHandlerProvider.overrideWithValue(audioHandler),
        playerControllerProvider.overrideWith(
          (ref) => controller = _SeekRecordingController(ref, state),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 320,
              height: 60,
              child: GestureDetector(
                onTap: onParentTap,
                onHorizontalDragEnd: (_) {
                  controller.nextCalls++;
                },
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: SizedBox(
                    width: 320,
                    height: 16,
                    child: MiniPlayerProgressBar(
                      key: const ValueKey('progress-under-test'),
                      // 用例里用可命名的 key 取尺寸/装饰。
                      horizontalInset: 8,
                      scrubEnabled: scrubEnabled,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
  return _Harness(controller);
}

class _SeekRecordingController extends PlayerController {
  _SeekRecordingController(super.ref, PlayerState initial) {
    state = initial;
  }

  final seeks = <Duration>[];
  int nextCalls = 0;
  int previousCalls = 0;

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    state = state.copyWith(position: position);
  }
}

class _Harness {
  const _Harness(this.controller);
  final _SeekRecordingController controller;
}
