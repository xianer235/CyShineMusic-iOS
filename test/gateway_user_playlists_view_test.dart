import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/gateway/gateway_client.dart';
import 'package:cy_shine_music/core/gateway/gateway_config.dart';
import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/models/enums.dart';
import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/features/gateway/gateway_user_playlists_view.dart';
import 'package:cy_shine_music/features/gateway/gateway_widgets.dart';

const _config = GatewayConfig(baseUrl: 'https://gateway.test', token: 'token');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('按当前音源拉平台个人歌单，并过滤掉别的平台', (tester) async {
    final client = _FakeGatewayClient()
      ..items = const [
        GatewayCollection(
          id: '100',
          source: 'netease',
          name: '我的网易云歌单',
          coverPath: null,
          creator: '小明',
          trackCount: 18,
        ),
        GatewayCollection(
          id: '200',
          source: 'qq',
          name: 'QQ 误入歌单',
          coverPath: null,
          creator: '',
          trackCount: 9,
        ),
      ];
    await _pumpPage(tester, client, source: MusicSource.wy);

    expect(client.requests, [
      ['netease'],
    ]);
    expect(find.text('我的网易云歌单'), findsOneWidget);
    expect(find.text('QQ 误入歌单'), findsNothing);
  });

  testWidgets('账号下没有歌单时提示平台登录，不当作加载失败', (tester) async {
    final client = _FakeGatewayClient()..items = const [];
    await _pumpPage(tester, client, source: MusicSource.wy);

    expect(find.text('没有读到 网易云 的个人歌单'), findsOneWidget);
    expect(find.textContaining('登录'), findsOneWidget);
  });

  testWidgets('不支持个人歌单的平台直接说明，不发请求', (tester) async {
    final client = _FakeGatewayClient();
    await _pumpPage(tester, client, source: MusicSource.kw);

    expect(client.requests, isEmpty);
    expect(find.text('这个平台暂不支持我的歌单'), findsOneWidget);
  });

  testWidgets('没有连接网关时提示去设置', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        gatewayConfigProvider.overrideWith(_NoGatewayConfigController.new),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
            body: SafeArea(
              child: UserPlaylistsView(source: MusicSource.wy),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('还没有连接网关'), findsOneWidget);
  });

  testWidgets('进页面时还没配网关，之后配好会自动重拉歌单', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final clientState = StateProvider<GatewayClient?>((ref) => null);
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        gatewayConfigProvider.overrideWith(_NoGatewayConfigController.new),
        gatewayClientProvider.overrideWith((ref) => ref.watch(clientState)),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
            body: SafeArea(child: UserPlaylistsView(source: MusicSource.wy)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('还没有连接网关'), findsOneWidget);

    final client = _FakeGatewayClient()
      ..items = const [
        GatewayCollection(
          id: '100',
          source: 'netease',
          name: '后来配好的歌单',
          coverPath: null,
          creator: '小明',
          trackCount: 3,
        ),
      ];
    container.read(clientState.notifier).state = client;
    await tester.pumpAndSettle();

    expect(client.requests, [
      ['netease'],
    ]);
    expect(find.text('后来配好的歌单'), findsOneWidget);
  });

  testWidgets('宽屏（iPad）按宽度排 4 列，长标题卡片不溢出', (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final client = _FakeGatewayClient()
      ..items = [
        for (var i = 0; i < 5; i++)
          GatewayCollection(
            id: '$i',
            source: 'netease',
            name: '这是一个很长很长很长很长的歌单标题用来验证换行 $i',
            coverPath: null,
            creator: '小明',
            trackCount: 18,
          ),
      ];
    await _pumpPage(tester, client, source: MusicSource.wy);

    final cards = find.byType(GatewayCollectionCard);
    expect(cards, findsNWidgets(5));
    final columns = {
      for (var i = 0; i < 4; i++) tester.getTopLeft(cards.at(i)).dx.round(),
    };
    expect(columns, hasLength(4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机竖屏长标题换行两行也不会撑爆卡片', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final client = _FakeGatewayClient()
      ..items = const [
        GatewayCollection(
          id: '100',
          source: 'netease',
          name: '这是一个很长很长很长很长的歌单标题用来验证换行',
          coverPath: null,
          creator: '小明',
          trackCount: 18,
        ),
      ];
    await _pumpPage(tester, client, source: MusicSource.wy);

    expect(find.byType(GatewayCollectionCard), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _pumpPage(
  WidgetTester tester,
  _FakeGatewayClient client, {
  MusicSource source = MusicSource.wy,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      gatewayConfigProvider.overrideWith(_FakeGatewayConfigController.new),
      gatewayClientProvider.overrideWithValue(client),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Scaffold(
          body: SafeArea(child: UserPlaylistsView(source: source)),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

class _FakeGatewayConfigController extends GatewayConfigController {
  @override
  Future<GatewayConfig> build() async => _config;
}

class _NoGatewayConfigController extends GatewayConfigController {
  @override
  Future<GatewayConfig> build() async => GatewayConfig.empty;
}

class _FakeGatewayClient implements GatewayClient {
  final List<List<String>> requests = <List<String>>[];
  List<GatewayCollection> items = const [];

  @override
  GatewayConfig get config => _config;

  @override
  String get baseUrl => _config.baseUrl;

  @override
  Map<String, String> get imageHeaders => const <String, String>{};

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试里没有实现 ${invocation.memberName}');

  @override
  Future<List<GatewayCollection>> userPlaylists({
    List<String> sources = const [],
  }) async {
    requests.add(sources);
    return items;
  }
}
