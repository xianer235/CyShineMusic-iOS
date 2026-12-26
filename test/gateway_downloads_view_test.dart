import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/gateway/gateway_client.dart';
import 'package:cy_shine_music/core/gateway/gateway_config.dart';
import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/core/ui/app_toast.dart';
import 'package:cy_shine_music/features/gateway/gateway_downloads_page.dart';

const _config = GatewayConfig(baseUrl: 'https://gateway.test', token: 'token');

void main() {
  testWidgets('切到下载记录页签拉历史记录，替换掉队列内容', (tester) async {
    final client = _FakeGatewayClient()
      ..queue = const GatewayDownloadQueue(
        tasks: [
          GatewayDownloadTask(
            id: 'q1',
            title: '晴天',
            artist: '周杰伦',
            status: 'completed',
          ),
        ],
        counts: {'completed': 1},
        total: 1,
        hasMore: false,
        progressMode: 'status',
      )
      ..historyPages = {
        1: const GatewayDownloadHistoryPage(
          tasks: [
            GatewayDownloadHistoryTask(
              id: 'h1',
              title: '夜曲',
              artist: '周杰伦',
              status: 'completed',
              finishedAt: '2026-12-26T02:03:04Z',
            ),
            GatewayDownloadHistoryTask(
              id: 'h2',
              title: '稻香',
              artist: '',
              status: 'failed',
              finishedAt: '',
            ),
          ],
          total: 2,
          page: 1,
        ),
      };
    await _pumpView(tester, client);

    await tester.tap(find.text('下载记录'));
    await tester.pumpAndSettle();

    expect(client.historyRequests, [1]);
    expect(find.text('共 2 条服务器下载记录'), findsOneWidget);
    expect(find.text('夜曲'), findsOneWidget);
    expect(find.text('稻香'), findsOneWidget);
    expect(find.text('晴天'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('下载记录不足时点加载更多追加下一页', (tester) async {
    final client = _FakeGatewayClient()
      ..historyPages = {
        1: const GatewayDownloadHistoryPage(
          tasks: [
            GatewayDownloadHistoryTask(
              id: 'h1',
              title: '七里香',
              artist: '周杰伦',
              status: 'completed',
              finishedAt: '',
            ),
          ],
          total: 2,
          page: 1,
        ),
        2: const GatewayDownloadHistoryPage(
          tasks: [
            GatewayDownloadHistoryTask(
              id: 'h2',
              title: '兰亭序',
              artist: '周杰伦',
              status: 'completed',
              finishedAt: '',
            ),
          ],
          total: 2,
          page: 2,
        ),
      };
    await _pumpView(tester, client);

    await tester.tap(find.text('下载记录'));
    await tester.pumpAndSettle();
    expect(find.text('七里香'), findsOneWidget);
    expect(find.text('加载更多'), findsOneWidget);

    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();

    expect(client.historyRequests, [1, 2]);
    expect(find.text('七里香'), findsOneWidget);
    expect(find.text('兰亭序'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('删除队列任务走 DELETE 接口，不当作 action 提交', (tester) async {
    final client = _FakeGatewayClient()
      ..queue = const GatewayDownloadQueue(
        tasks: [
          GatewayDownloadTask(
            id: 'q1',
            title: '七里香',
            artist: '周杰伦',
            status: 'completed',
          ),
        ],
        counts: {'completed': 1},
        total: 1,
        hasMore: false,
        progressMode: 'status',
      );
    await _pumpView(tester, client);

    await tester.tap(
      find.descendant(
        of: find.byType(SegmentedButton<int>),
        matching: find.text('已完成 1'),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除任务'));
    await tester.pumpAndSettle();

    expect(client.deleted, ['q1']);
    expect(client.actions, isEmpty);

    // 让成功提示的自动关闭计时器走完，避免测试结束时还有挂起的 Timer。
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('进页时未配网关，后来配好会立即拉队列（不等 5 秒轮询）', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final clientState = StateProvider<GatewayClient?>((ref) => null);
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        gatewayConfigProvider.overrideWith(_FakeGatewayConfigController.new),
        gatewayClientProvider.overrideWith((ref) => ref.watch(clientState)),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: (context, child) =>
              AppToastOverlay(child: child ?? const SizedBox.shrink()),
          home: const Scaffold(body: SafeArea(child: ServerDownloadsView())),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('还没有连接网关'), findsOneWidget);

    final client = _FakeGatewayClient()
      ..queue = const GatewayDownloadQueue(
        tasks: [
          GatewayDownloadTask(
            id: 'q1',
            title: '晴天',
            artist: '周杰伦',
            status: 'downloading',
          ),
        ],
        counts: {'downloading': 1},
        total: 1,
        hasMore: false,
        progressMode: 'status',
      );
    container.read(clientState.notifier).state = client;
    await tester.pumpAndSettle();

    expect(find.text('晴天'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

Future<void> _pumpView(WidgetTester tester, _FakeGatewayClient client) async {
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
        builder: (context, child) =>
            AppToastOverlay(child: child ?? const SizedBox.shrink()),
        home: const Scaffold(body: SafeArea(child: ServerDownloadsView())),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

class _FakeGatewayConfigController extends GatewayConfigController {
  @override
  Future<GatewayConfig> build() async => _config;
}

class _FakeGatewayClient implements GatewayClient {
  GatewayDownloadQueue queue = const GatewayDownloadQueue(
    tasks: [],
    counts: {},
    total: 0,
    hasMore: false,
    progressMode: 'status',
  );
  Map<int, GatewayDownloadHistoryPage> historyPages =
      const <int, GatewayDownloadHistoryPage>{};
  final List<int> historyRequests = <int>[];
  final List<String> deleted = <String>[];
  final List<String> actions = <String>[];

  @override
  GatewayConfig get config => _config;

  @override
  String get baseUrl => _config.baseUrl;

  @override
  Map<String, String> get imageHeaders => const <String, String>{};

  @override
  Future<GatewayDownloadQueue> downloadQueue({
    String? status,
    int page = 1,
  }) async => queue;

  @override
  Future<GatewayDownloadHistoryPage> downloadHistory({
    int page = 1,
    int pageSize = 30,
  }) async {
    historyRequests.add(page);
    return historyPages[page] ??
        GatewayDownloadHistoryPage(tasks: const [], total: 0, page: page);
  }

  @override
  Future<void> deleteDownloadTask(String id) async {
    deleted.add(id);
  }

  @override
  Future<void> downloadAction(String id, String action) async {
    actions.add('$id:$action');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试里没有实现 ${invocation.memberName}');
}
