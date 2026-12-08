import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/gateway/gateway_client.dart';
import 'package:cy_shine_music/core/gateway/gateway_config.dart';
import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/features/nas/nas_library_page.dart';
import 'package:cy_shine_music/features/player/player_audio_handler.dart';

/// 服务器库多选：「整组下载」只覆盖按歌手/专辑整块拿走，想挑几首混着听
/// 以前只能一首首点行尾图标。这里守住新入口的行为：进得去、勾得上、
/// 计数与体积跟着变、取消后回到普通条。
const _config = GatewayConfig(baseUrl: 'https://gateway.test', token: 'token');

final _tracks = <NasTrack>[
  NasTrack(
    id: 'a',
    title: '歌曲一',
    artist: '歌手',
    album: '专辑',
    duration: 180,
    size: 30 * 1024 * 1024,
  ),
  NasTrack(
    id: 'b',
    title: '歌曲二',
    artist: '歌手',
    album: '专辑',
    duration: 200,
    size: 20 * 1024 * 1024,
  ),
  NasTrack(
    id: 'c',
    title: '歌曲三',
    artist: '歌手',
    album: '专辑',
    duration: 220,
    size: 10 * 1024 * 1024,
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('进入多选、勾选两首、再取消', (tester) async {
    await _pumpPage(tester);

    await tester.tap(find.byKey(const ValueKey('nas-selection-enter')));
    await tester.pump();
    expect(find.byKey(const ValueKey('nas-selection-bar')), findsOneWidget);
    expect(find.textContaining('点歌曲勾选'), findsOneWidget);
    // 没有勾选时下载按钮是禁用的，避免「点了没反应」。
    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('nas-selection-download')),
    );
    expect(button.onPressed, isNull);

    await tester.tap(find.text('歌曲一'));
    await tester.pump();
    expect(find.textContaining('已选 1 首'), findsOneWidget);

    await tester.tap(find.text('歌曲二'));
    await tester.pump();
    expect(find.textContaining('已选 2 首'), findsOneWidget);
    // 两首 30MB + 20MB，整数兆不显示小数位。
    expect(find.textContaining('约 50 MB'), findsOneWidget);

    // 再点一次 = 取消勾选。
    await tester.tap(find.text('歌曲一'));
    await tester.pump();
    expect(find.textContaining('已选 1 首'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('nas-selection-cancel')));
    await tester.pump();
    expect(find.byKey(const ValueKey('nas-selection-bar')), findsNothing);
    expect(find.byKey(const ValueKey('nas-selection-enter')), findsOneWidget);
  });
}

Future<void> _pumpPage(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(() {
    tester.view.resetDevicePixelRatio();
    tester.view.resetPhysicalSize();
  });

  final prefs = await SharedPreferences.getInstance();
  final audioHandler = PlayerAudioHandler();
  addTearDown(() => unawaited(audioHandler.disposeHandler()));

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        playerAudioHandlerProvider.overrideWithValue(audioHandler),
        gatewayConfigProvider.overrideWith(_FakeConfigController.new),
        gatewayClientProvider.overrideWithValue(_FakeClient()),
      ],
      child: const MaterialApp(home: Scaffold(body: NasLibraryPage())),
    ),
  );
  await tester.pumpAndSettle();
}

class _FakeConfigController extends GatewayConfigController {
  @override
  Future<GatewayConfig> build() async => _config;
}

class _FakeClient implements GatewayClient {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试里没有实现 ${invocation.memberName}');

  @override
  String? coverUrl(String? path) => null;

  @override
  Map<String, String> get imageHeaders => const <String, String>{};

  @override
  Future<NasTrackPage> libraryTracks({
    int offset = 0,
    int limit = 100,
    String? query,
    String? sort,
  }) async => NasTrackPage(
    tracks: offset == 0 ? _tracks : const <NasTrack>[],
    total: _tracks.length,
    offset: offset,
    limit: limit,
    hasMore: false,
  );
}
