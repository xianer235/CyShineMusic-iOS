import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/gateway/gateway_client.dart';
import 'package:cy_shine_music/core/gateway/gateway_config.dart';
import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/core/models/enums.dart';
import 'package:cy_shine_music/features/gateway/gateway_categories_page.dart';
import 'package:cy_shine_music/features/gateway/gateway_widgets.dart';

const _config = GatewayConfig(baseUrl: 'https://gateway.test', token: 'token');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('分类页按传入的平台拉分类，换平台会重新请求', (tester) async {
    final client = _FakeGatewayClient();
    await _pumpPage(tester, client, source: MusicSource.wy);

    expect(find.text('摇滚'), findsOneWidget);
    expect(client.requests.single, ['netease']);

    // 平台由浏览页顶部统一切换，这里只负责「换 source 就重新拉」。
    await _pumpPage(tester, client, source: MusicSource.tx);

    expect(client.requests.length, 2);
    expect(client.requests.last, ['qq']);
    expect(find.text('摇滚'), findsOneWidget);
  });

  testWidgets('「全部」分类虽然 id 为空也要显示（真实页面过滤逻辑）', (tester) async {
    // 回归：music-dl「全部」分类的 href 只有 category_name、无 category_id，
    // 网关解析出 id 为空但 name 为「全部」。页面若按 id 过滤就会把它吞掉。
    final client = _FakeGatewayClient()
      ..items = const [
        GatewayCollection(
          id: '',
          source: 'netease',
          name: '全部',
          coverPath: null,
          creator: '',
          trackCount: 0,
          kind: 'category',
        ),
        GatewayCollection(
          id: '流行',
          source: 'netease',
          name: '流行',
          coverPath: null,
          creator: '',
          trackCount: 0,
          kind: 'category',
        ),
      ];
    await _pumpPage(tester, client);

    expect(find.text('全部'), findsOneWidget);
    expect(find.text('流行'), findsOneWidget);
  });

  testWidgets('分类页没有网关时提示去设置，而不是空白', (tester) async {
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
              child: PlaylistCategoriesView(source: MusicSource.wy),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('还没有连接网关'), findsOneWidget);
  });

  testWidgets('进页时还没配网关，之后配好会自动拉分类', (tester) async {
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
            body: SafeArea(
              child: PlaylistCategoriesView(source: MusicSource.wy),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('还没有连接网关'), findsOneWidget);

    final client = _FakeGatewayClient();
    container.read(clientState.notifier).state = client;
    await tester.pump();
    await tester.pumpAndSettle();

    expect(client.requests, [
      ['netease'],
    ]);
    expect(find.text('摇滚'), findsOneWidget);
  });

  testWidgets('分类歌单页在平板宽屏排 4 列，长标题卡片不溢出', (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final client = _FakeGatewayClient()
      ..playlistItems = [
        for (var i = 0; i < 5; i++)
          GatewayCollection(
            id: '$i',
            source: 'netease',
            name: '这是一个很长很长很长很长的分类歌单标题用来验证换行 $i',
            coverPath: null,
            creator: '小明',
            trackCount: 18,
          ),
      ];
    await _pumpCategoryPlaylists(tester, client);

    final cards = find.byType(GatewayCollectionCard);
    expect(cards, findsNWidgets(5));
    final columns = {
      for (var i = 0; i < 4; i++) tester.getTopLeft(cards.at(i)).dx.round(),
    };
    expect(columns, hasLength(4));
    expect(tester.takeException(), isNull);
  });
}

Future<void> _pumpCategoryPlaylists(
  WidgetTester tester,
  _FakeGatewayClient client,
) async {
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
      child: const MaterialApp(
        home: Scaffold(
          body: SafeArea(
            child: GatewayCategoryPlaylistsPage(
              source: 'netease',
              categoryId: 'rock',
              categoryName: '摇滚',
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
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
          body: SafeArea(child: PlaylistCategoriesView(source: source)),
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

/// 模拟「没有配置网关」：provider 返回 null，页面应给出去设置的入口。
class _NoGatewayConfigController extends GatewayConfigController {
  @override
  Future<GatewayConfig> build() async => GatewayConfig.empty;
}

class _FakeGatewayClient implements GatewayClient {
  final List<List<String>> requests = <List<String>>[];
  List<GatewayCollection>? items;
  List<GatewayCollection>? playlistItems;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试里没有实现 ${invocation.memberName}');

  @override
  Map<String, String> get imageHeaders => const <String, String>{};

  @override
  Future<List<GatewayCollection>> categoryPlaylists({
    required String source,
    required String categoryId,
    String? categoryName,
    int page = 1,
  }) async => playlistItems ?? const <GatewayCollection>[];

  @override
  Future<List<GatewayCollection>> playlistCategories({
    List<String> sources = const [],
  }) async {
    requests.add(sources);
    final source = sources.isEmpty ? 'netease' : sources.first;
    if (items != null) return items!;
    return [
      GatewayCollection(
        id: '$source-rock',
        source: source,
        name: '摇滚',
        coverPath: null,
        creator: '',
        trackCount: 0,
      ),
    ];
  }
}
