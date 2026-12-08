import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/core/ui/marquee_text.dart';
import 'package:cy_shine_music/features/player/lyric_parser.dart';
import 'package:cy_shine_music/features/player/player_audio_handler.dart';
import 'package:cy_shine_music/features/player/player_controller.dart';
import 'package:cy_shine_music/features/player/player_models.dart';
import 'package:cy_shine_music/features/shell/widgets/dock_bottom_navigation.dart';

/// Dock 播放条歌词行：展开时显示当前那一句，收起成胶囊时不显示。
///
/// 收起态胶囊只有一行标题的位置，多一行歌词会把它挤成两行、还会和菜单行
/// 抢高度；展开态才腾得出第三行。这里从渲染结果上守住这个约定，同时顺带
/// 守住三行不会溢出（溢出会直接让测试报错）。
const _track = PlayerTrack(
  id: 'dock-lyric',
  kind: PlayerTrackKind.remote,
  title: '歌词测试',
  artist: '栖弦',
  album: '测试专辑',
  sourceLabel: '测试源',
  qualityLabel: '标准',
);

const _lyrics = KaraokeLyrics([
  KaraokeLyricLine(startMs: 0, endMs: 4000, text: '第一句歌词'),
  KaraokeLyricLine(startMs: 4000, endMs: 8000, text: '第二句歌词'),
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('展开态显示当前那一句歌词', (tester) async {
    await _pumpDock(tester, reveal: 1, position: const Duration(seconds: 5));
    final line = find.byKey(const ValueKey('dock-lyric-line'));
    expect(line, findsOneWidget);
    expect(tester.widget<MarqueeText>(line).text, '第二句歌词');
  });

  testWidgets('收起成胶囊后不显示歌词', (tester) async {
    await _pumpDock(tester, reveal: 0, position: const Duration(seconds: 5));
    expect(find.byKey(const ValueKey('dock-lyric-line')), findsNothing);
  });

  testWidgets('没有歌词时展开态只有歌名与歌手，不留空行', (tester) async {
    await _pumpDock(
      tester,
      reveal: 1,
      position: const Duration(seconds: 5),
      lyrics: const KaraokeLyrics([]),
    );
    expect(find.byKey(const ValueKey('dock-lyric-line')), findsNothing);
    // 展开/收起两层都渲染了文字（靠透明度交叉淡入），所以限定在展开层里数。
    final expanded = find.byKey(const ValueKey('dock-controls-expanded'));
    expect(
      find.descendant(of: expanded, matching: find.text('歌词测试')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: expanded, matching: find.text('栖弦')),
      findsOneWidget,
    );
  });
  testWidgets('前奏阶段不抢跑第一句歌词', (tester) async {
    await _pumpDock(
      tester,
      reveal: 1,
      position: const Duration(seconds: 2),
      lyrics: const KaraokeLyrics([
        KaraokeLyricLine(startMs: 8000, endMs: 12000, text: '八秒才开口'),
        KaraokeLyricLine(startMs: 12000, endMs: 16000, text: '第二句歌词'),
      ]),
    );
    expect(find.byKey(const ValueKey('dock-lyric-line')), findsNothing);
    final expanded = find.byKey(const ValueKey('dock-controls-expanded'));
    expect(
      find.descendant(of: expanded, matching: find.text('栖弦')),
      findsOneWidget,
    );
  });

  testWidgets('开头几行是制作人员时不留歌词行', (tester) async {
    await _pumpDock(
      tester,
      reveal: 1,
      position: const Duration(seconds: 1),
      lyrics: const KaraokeLyrics([
        KaraokeLyricLine(startMs: 0, endMs: 1000, text: '作词 : 某某'),
        KaraokeLyricLine(startMs: 1000, endMs: 2000, text: '作曲 : 某某'),
        KaraokeLyricLine(startMs: 2000, endMs: 6000, text: '第一句歌词'),
      ]),
    );
    expect(find.byKey(const ValueKey('dock-lyric-line')), findsNothing);
  });
}

Future<void> _pumpDock(
  WidgetTester tester, {
  required double reveal,
  required Duration position,
  KaraokeLyrics lyrics = _lyrics,
}) async {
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
          (ref) => _StaticController(
            ref,
            PlayerState(
              track: _track,
              duration: const Duration(minutes: 3),
              position: position,
              lyrics: lyrics,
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

class _StaticController extends PlayerController {
  _StaticController(super.ref, PlayerState initialState) {
    state = initialState;
  }
}
