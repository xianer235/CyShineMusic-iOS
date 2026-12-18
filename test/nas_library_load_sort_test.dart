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

/// 服务器库进入就翻页读完整个曲库（不再只给前 100 首），
/// 排序在本地做：切字段会带默认方向，再点升/降序可以反过来。
const _config = GatewayConfig(baseUrl: 'https://gateway.test', token: 'token');

const _tracks = <NasTrack>[
  NasTrack(
    id: '1',
    title: 'Charlie',
    artist: 'B',
    album: 'X',
    duration: 100,
    size: 30 * 1024 * 1024,
  ),
  NasTrack(
    id: '2',
    title: 'Alpha',
    artist: 'C',
    album: 'X',
    duration: 300,
    size: 10 * 1024 * 1024,
    modifiedAt: '2026-12-02 10:00:00',
  ),
  NasTrack(
    id: '3',
    title: 'Bravo',
    artist: 'A',
    album: 'Y',
    duration: 200,
    size: 20 * 1024 * 1024,
    modifiedAt: '2026-12-05 09:00:00',
  ),
  NasTrack(
    id: '4',
    title: 'Delta',
    artist: 'D',
    album: 'Y',
    duration: 50,
    size: 40 * 1024 * 1024,
    modifiedAt: '2026-12-01 08:00:00',
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('服务器库一次翻页读完，并支持按大小升/降序切换', (tester) async {
    final client = _PagedClient(_tracks, pageSize: 2);
    await _pumpPage(tester, client);

    expect(client.calls, 2);
    expect(find.text('4 首'), findsOneWidget);
    _expectOrder(tester, ['Alpha', 'Bravo', 'Charlie', 'Delta']);

    await tester.tap(find.byKey(const ValueKey('nas-sort-button')));
    await tester.pumpAndSettle();
    expect(find.text('歌曲排序'), findsOneWidget);
    expect(find.text('标题'), findsOneWidget);
    expect(find.text('歌手'), findsOneWidget);
    expect(find.text('专辑'), findsOneWidget);
    expect(find.text('时长'), findsOneWidget);
    expect(find.text('大小'), findsOneWidget);
    expect(find.text('添加时间'), findsOneWidget);

    // 切到「大小」默认从大到小，方便挑大文件删。
    await tester.tap(find.text('大小'));
    await tester.pumpAndSettle();
    _expectOrder(tester, ['Delta', 'Charlie', 'Bravo', 'Alpha']);

    // 再切「升序」就从最小排起。
    await tester.tap(find.text('升序'));
    await tester.pumpAndSettle();
    _expectOrder(tester, ['Alpha', 'Bravo', 'Charlie', 'Delta']);

    // 「添加时间」= 网关 modified_at，默认最新在前，没有时间的 Charlie 垫底。
    await tester.tap(find.text('添加时间'));
    await tester.pumpAndSettle();
    _expectOrder(tester, ['Bravo', 'Alpha', 'Delta', 'Charlie']);

    // 换「升序」最旧在前，没有时间的仍然垫底（不会跑到最前）。
    await tester.tap(find.text('升序'));
    await tester.pumpAndSettle();
    _expectOrder(tester, ['Delta', 'Alpha', 'Bravo', 'Charlie']);
  });
}

void _expectOrder(WidgetTester tester, List<String> titles) {
  final ys = [
    for (final title in titles) tester.getTopLeft(find.text(title)).dy,
  ];
  for (var i = 1; i < ys.length; i++) {
    expect(
      ys[i],
      greaterThan(ys[i - 1]),
      reason: '${titles[i]} 应该排在 ${titles[i - 1]} 后面',
    );
  }
}

Future<void> _pumpPage(WidgetTester tester, GatewayClient client) async {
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
        gatewayClientProvider.overrideWithValue(client),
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

class _PagedClient implements GatewayClient {
  _PagedClient(this.all, {required this.pageSize});

  final List<NasTrack> all;
  final int pageSize;
  int calls = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试里没有实现 ${invocation.memberName}');

  @override
  Map<String, String> get imageHeaders => const <String, String>{};

  @override
  Future<NasTrackPage> libraryTracks({
    int offset = 0,
    int limit = 100,
    String? query,
    String? sort,
  }) async {
    calls++;
    final end = (offset + pageSize).clamp(0, all.length);
    final slice = offset >= all.length
        ? const <NasTrack>[]
        : all.sublist(offset, end);
    return NasTrackPage(
      tracks: slice,
      total: all.length,
      offset: offset,
      limit: pageSize,
      hasMore: end < all.length,
    );
  }
}
