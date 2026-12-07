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

/// Dock 播放条：三个按钮必须各点各的。
///
/// 展开态（标题 + 上一首/播放/下一首）和收起态（标题 + 播放）是同一个 Stack
/// 里叠着的两层，靠 Opacity 交叉淡入。Opacity 只影响绘制、不影响命中测试，
/// 所以收起后展开层那个看不见的「下一首」仍占着最右一格，正好盖住收起态的
/// 播放键——点下一首变成播放/暂停，而收起态本来也看不到「下一首」。
/// 这里从行为上守住：谁淡出谁交出点击。
const _track = PlayerTrack(
  id: 'dock-controls',
  kind: PlayerTrackKind.remote,
  title: '按钮测试',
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

  testWidgets('展开态点下一首走切歌，不是播放/暂停', (tester) async {
    final calls = await _pumpDock(tester, reveal: 1);
    await tester.tap(_control('dock-controls-expanded', '下一首'));
    await tester.pump();
    expect(calls, ['next']);
  });

  testWidgets('展开态上一首与播放键也各回各家', (tester) async {
    final calls = await _pumpDock(tester, reveal: 1);
    await tester.tap(_control('dock-controls-expanded', '上一首'));
    await tester.pump();
    await tester.tap(_control('dock-controls-expanded', '播放'));
    await tester.pump();
    expect(calls, ['previous', 'toggle']);
  });

  testWidgets('展开态时收起层整层不接手势', (tester) async {
    await _pumpDock(tester, reveal: 1);
    expect(_ignoring(tester, 'dock-controls-expanded'), isFalse);
    expect(_ignoring(tester, 'dock-controls-compact'), isTrue);
  });

  testWidgets('收起态只留播放键，展开层整层让位', (tester) async {
    final calls = await _pumpDock(tester, reveal: 0);
    expect(_ignoring(tester, 'dock-controls-expanded'), isTrue);
    expect(_ignoring(tester, 'dock-controls-compact'), isFalse);
    await tester.tap(_control('dock-controls-compact', '播放'));
    await tester.pump();
    expect(calls, ['toggle']);
  });
}

/// 两层各有一个播放键（同一个 widget 用在两处），按 tooltip 找会撞车，
/// 得先限定在哪一层里找。
Finder _control(String scopeKey, String tooltip) => find.descendant(
  of: find.byKey(ValueKey(scopeKey)),
  matching: find.byTooltip(tooltip),
);

bool _ignoring(WidgetTester tester, String key) =>
    tester.widget<IgnorePointer>(find.byKey(ValueKey(key))).ignoring;

Future<List<String>> _pumpDock(
  WidgetTester tester, {
  required double reveal,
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
  final calls = <String>[];

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        playerAudioHandlerProvider.overrideWithValue(audioHandler),
        playerControllerProvider.overrideWith(
          (ref) => _RecordingController(
            ref,
            const PlayerState(
              track: _track,
              duration: Duration(minutes: 3),
              canPlayPrevious: true,
              canPlayNext: true,
            ),
            calls,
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
  return calls;
}

class _RecordingController extends PlayerController {
  _RecordingController(super.ref, PlayerState initialState, this.calls) {
    state = initialState;
  }

  final List<String> calls;

  @override
  Future<void> playPrevious() async => calls.add('previous');

  @override
  Future<void> playNext() async => calls.add('next');

  @override
  Future<void> toggle() async => calls.add('toggle');
}
