import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/features/player/player_audio_handler.dart';
import 'package:cy_shine_music/features/player/player_controller.dart';
import 'package:cy_shine_music/features/player/player_models.dart';
import 'package:cy_shine_music/features/shell/player_transition.dart';
import 'package:cy_shine_music/router.dart';

/// 播放页展开 / 收起的那层圆角表面，起点和终点都取自 `surfaceKey` 的实测矩形。
///
/// 这个锚点以前只挂在悬浮播放条上（native / dualCapsule 两种导航模式），
/// Dock 模式没有，于是转场退化成 `PlayerTransition.sourceSurface` 里那个
/// 「整行宽、56 高、贴着底边」的兜底矩形——位置正好压在菜单行上，收起动画
/// 看起来就是在和 tab 打架。这里守住落点，别再退回去。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Dock 模式收起时落点是播放条本身，不是菜单行', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });

    final preferences = await SharedPreferences.getInstance();
    final audioHandler = PlayerAudioHandler();
    addTearDown(() => unawaited(audioHandler.disposeHandler()));
    final router = createAppRouter(initialLocation: '/songs');
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          playerAudioHandlerProvider.overrideWithValue(audioHandler),
          playerControllerProvider.overrideWith(
            (ref) => _SeededController(
              ref,
              const PlayerState(
                track: PlayerTrack(
                  id: 'dock-anchor',
                  kind: PlayerTrackKind.remote,
                  title: '锚点测试',
                  artist: '栖弦',
                  album: '测试专辑',
                  sourceLabel: '测试源',
                  qualityLabel: '标准',
                ),
                duration: Duration(minutes: 3),
              ),
            ),
          ),
        ],
        child: MaterialApp.router(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(useMaterial3: true),
          routerConfig: router,
        ),
      ),
    );
    await _pumpUi(tester);

    final strip = tester.getRect(
      find.byKey(const ValueKey('dock-player-strip')),
    );
    final transition = tester
        .widget<PlayerTransitionScope>(find.byType(PlayerTransitionScope))
        .transition;

    router.go('/player', extra: '/songs');
    await _pumpUi(tester);

    final landed = transition.collapsedSurface;
    expect(landed, isNotNull, reason: '展开时应当量到播放条的矩形');
    expect(landed!.left, closeTo(strip.left, 0.5));
    expect(landed.top, closeTo(strip.top, 0.5));
    expect(landed.width, closeTo(strip.width, 0.5));
    expect(landed.height, closeTo(strip.height, 0.5));

    // 兜底矩形固定在“距底边 64 起、高 56”，与真实播放条差了大半个菜单行。
    expect(landed.top, isNot(closeTo(844 - 34 - 64, 1)));
    expect(tester.takeException(), isNull);
  });
}

class _SeededController extends PlayerController {
  _SeededController(super.ref, PlayerState initialState) {
    state = initialState;
  }
}

Future<void> _pumpUi(WidgetTester tester) async {
  for (var index = 0; index < 12; index++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
