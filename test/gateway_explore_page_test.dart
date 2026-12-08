import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/gateway/gateway_client.dart';
import 'package:cy_shine_music/core/gateway/gateway_config.dart';
import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/storage/search_history_store.dart';
import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/features/gateway/gateway_explore_page.dart';
import 'package:cy_shine_music/features/gateway/gateway_widgets.dart';

const _config = GatewayConfig(baseUrl: 'https://gateway.test', token: 'token');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('搜索后会写历史，空输入时露出 chips 并可再次搜索或长按删除', (tester) async {
    final client = _FakeGatewayClient();
    final container = await _pumpPage(tester, client);

    await tester.tap(find.byType(TextField));
    await tester.enterText(find.byType(TextField), '测试歌曲');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();

    expect(container.read(searchHistoryProvider), ['测试歌曲']);
    expect(find.text('没搜到'), findsOneWidget);

    // 清空输入但保持焦点：历史 chips 出现。
    await tester.tap(find.byTooltip('清空'));
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('最近搜索'), findsOneWidget);
    final chip = find.widgetWithText(InputChip, '测试歌曲');
    expect(chip, findsOneWidget);

    // 点 chip 等同于再搜一次。
    await tester.tap(chip);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(client.searchCalls, 2);

    // 重新聚焦清空，长按 chip 删除这条历史。
    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.tap(find.byTooltip('清空'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.longPress(find.widgetWithText(InputChip, '测试歌曲'));
    await tester.pump();

    expect(container.read(searchHistoryProvider), isEmpty);
    expect(find.text('最近搜索'), findsNothing);
  });

  testWidgets('分类入口固定在筛选行右侧，首屏就看得见', (tester) async {
    await _pumpPage(tester, _FakeGatewayClient());

    final entry = find.byKey(const ValueKey('gateway-categories-entry'));
    expect(entry, findsOneWidget);

    // 它以前接在平台 chip 的横滑列表末尾，五个平台一挤就被推到屏幕外——
    // 用户既看不见也想不到要滑。这里连位置一起守住：必须整个落在屏内。
    final rect = tester.getRect(entry);
    final screenWidth =
        tester.view.physicalSize.width / tester.view.devicePixelRatio;
    expect(rect.left, greaterThan(0));
    expect(rect.right, lessThanOrEqualTo(screenWidth));
  });

  testWidgets('上游解析失败（424）时提示更新网关，而不是笼统的搜索失败', (tester) async {    final client = _FakeGatewayClient(upstreamParseFailed: true);
    await _pumpPage(tester, client);

    await tester.enterText(find.byType(TextField), '测试歌曲');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('需要更新网关'), findsOneWidget);
    expect(find.textContaining('音乐源页面结构变了'), findsOneWidget);
    expect(find.text('搜索失败'), findsNothing);
  });

  testWidgets('搜索类型切到专辑后按 album 查询并显示专辑卡片', (tester) async {
    final client = _FakeGatewayClient(
      collectionResults: const [
        GatewayCollection(
          id: 'album-1',
          source: 'netease',
          name: '范特西',
          coverPath: null,
          creator: '周杰伦',
          trackCount: 10,
        ),
      ],
    );
    await _pumpPage(tester, client);

    await tester.tap(find.byTooltip('搜索类型'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('搜专辑'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '范特西');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();

    expect(client.lastType, 'album');
    // 搜索框里也有「范特西」，所以按卡片找，不能只按文字。
    expect(find.widgetWithText(GatewayCollectionCard, '范特西'), findsOneWidget);
    expect(find.text('没搜到'), findsNothing);
  });
}

Future<ProviderContainer> _pumpPage(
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
        home: Scaffold(body: SafeArea(child: GatewayExplorePage())),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

class _FakeGatewayConfigController extends GatewayConfigController {
  @override
  Future<GatewayConfig> build() async => _config;
}

class _FakeGatewayClient implements GatewayClient {
  _FakeGatewayClient({
    this.upstreamParseFailed = false,
    this.collectionResults = const <GatewayCollection>[],
  });

  final bool upstreamParseFailed;
  final List<GatewayCollection> collectionResults;
  int searchCalls = 0;
  String? lastType;

  // 只实现页面实际用到的几个方法；其余走 noSuchMethod，避免为了一个
  // 测试去构造真实的 GatewayClient（它会在测试宿主上初始化原生网络适配器）。
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试里没有实现 ${invocation.memberName}');

  @override
  String? coverUrl(String? path) => null;

  @override
  Map<String, String> get imageHeaders => const <String, String>{};

  @override
  Future<List<GatewayCollection>> recommend() async =>
      const <GatewayCollection>[];

  // 首页并发拉三路；「我的歌单」依赖上游登录态，这里按未配置返回空。
  @override
  Future<List<GatewayCollection>> userPlaylists() async =>
      const <GatewayCollection>[];

  @override
  Future<List<GatewayToplistGroup>> toplists() async =>
      const <GatewayToplistGroup>[];

  @override
  Future<
    ({
      List<GatewayTrack> songs,
      List<GatewayCollection> collections,
      int total,
      bool hasMore,
    })
  >
  search({
    required String query,
    String type = 'song',
    List<String> sources = const [],
    int page = 1,
  }) async {
    searchCalls++;
    lastType = type;
    if (upstreamParseFailed) {
      throw const GatewayException(
        GatewayErrorKind.server,
        '上游页面解析失败',
        statusCode: 424,
        requestId: 'req-1',
      );
    }
    final collections = type == 'song'
        ? const <GatewayCollection>[]
        : collectionResults;
    return (
      songs: const <GatewayTrack>[],
      collections: collections,
      total: collections.length,
      hasMore: false,
    );
  }
}
