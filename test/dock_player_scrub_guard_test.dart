import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/features/player/player_audio_handler.dart';
import 'package:cy_shine_music/features/player/player_controller.dart';
import 'package:cy_shine_music/features/player/player_models.dart';
import 'package:cy_shine_music/features/shell/widgets/dock_bottom_navigation.dart';
import 'package:cy_shine_music/features/shell/widgets/mini_player_progress.dart';

/// Dock 播放条的防误触边界：进度条只在完全展开时可拖。
///
/// 收起后播放条并入菜单行，只剩 42% 宽、贴着底部，那条 16pt 的拖动热区正好
/// 在拇指去点菜单的路径上——擦一下就把歌跳走了。收起态保留轻点打开播放页和
/// 左右滑切歌，只关掉拖进度。这里守住「谁来决定能不能拖」这根线。
const _track = PlayerTrack(
  id: 'dock-scrub-guard',
  kind: PlayerTrackKind.remote,
  title: '防误触测试',
  artist: '栖弦',
  album: '测试专辑',
  sourceLabel: '测试源',
  qualityLabel: '标准',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('完全展开时进度条可以拖', (tester) async {
    await _pumpDock(tester, reveal: 1);
    expect(_progressBar(tester).scrubEnabled, isTrue);
  });

  testWidgets('收进菜单行后进度条不再接收拖动', (tester) async {
    await _pumpDock(tester, reveal: 0);
    expect(_progressBar(tester).scrubEnabled, isFalse);
  });

  testWidgets('收起途中就已经关掉拖动，不会在中间态误触', (tester) async {
    await _pumpDock(tester, reveal: 0.9);
    expect(_progressBar(tester).scrubEnabled, isFalse);
  });
}

MiniPlayerProgressBar _progressBar(WidgetTester tester) =>
    tester.widget<MiniPlayerProgressBar>(
      find.byKey(const ValueKey('dock-progress')),
    );

Future<void> _pumpDock(WidgetTester tester, {required double reveal}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(() {
    tester.view.resetDevicePixelRatio();
    tester.view.resetPhysicalSize();
  });

  final preferences = await SharedPreferences.getInstance();
  final audioHandler = PlayerAudioHandler();
  addTearDown(() => unawaited(audioHandler.disposeHandler()));

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        playerAudioHandlerProvider.overrideWithValue(audioHandler),
        playerControllerProvider.overrideWith(
          (ref) => _SeededController(
            ref,
            const PlayerState(
              track: _track,
              duration: Duration(minutes: 3),
              canPlayPrevious: true,
              canPlayNext: true,
            ),
          ),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: DockBottomNavigation(
                  location: '/songs',
                  routeLocation: '/songs',
                  showPlayer: true,
                  visible: true,
                  reveal: AlwaysStoppedAnimation<double>(reveal),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  for (var index = 0; index < 4; index++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

class _SeededController extends PlayerController {
  _SeededController(super.ref, PlayerState initialState) {
    state = initialState;
  }
}
