import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/gateway/gateway_client.dart';
import 'package:cy_shine_music/core/gateway/gateway_config.dart';
import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/features/settings/playlist_backup_page.dart';

const _config = GatewayConfig(baseUrl: 'https://gateway.test', token: 'token');

/// 这一页最容易出问题的两处：
///   1. 两张卡（备份 / 同步）的文案要能让人分清是两件不同的事；
///   2. 备份存不进去时，要直接说出「备份位置」怎么了，而不是只报一句
///      「服务器没有开启数据目录」让用户去猜。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('storage 段解析：能写时带路径，没开时说没开', () {
    final ready = GatewayStorage.fromJson({
      'configured': true,
      'writable': true,
      'path': '/data/app-state',
    });
    expect(ready.ready, isTrue);
    expect(ready.summary, contains('/data/app-state'));

    final missing = GatewayStorage.fromJson({
      'configured': false,
      'writable': false,
      'problem': '没有设置 GATEWAY_DATA_DIR，备份没地方存',
    });
    expect(missing.ready, isFalse);
    expect(missing.summary, '没开启');

    final broken = GatewayStorage.fromJson({
      'configured': true,
      'writable': false,
      'path': '/data/app-state',
      'problem': '建不出备份目录，多半是 /data 的权限',
    });
    expect(broken.ready, isFalse);
    expect(broken.summary, contains('权限'));
  });

  test('旧版网关没有 storage 段时按未知处理，不崩', () {
    final health = GatewayHealth.fromJson({
      'status': 'ok',
      'version': '0.6.3',
      'upstream': {'reachable': true, 'auth': {'valid': true}},
    });
    expect(health.storage, isNull);
    expect(health.isHealthy, isTrue);
  });

  testWidgets('备份位置可用时显示具体目录', (tester) async {
    await _pump(tester, _FakeGatewayClient(storage: _readyStorage));

    expect(find.text('备份（换手机用）'), findsOneWidget);
    expect(find.text('同步到电脑端（music-dl）'), findsOneWidget);
    expect(find.text('备份位置可用'), findsOneWidget);
    expect(find.text('/data/app-state'), findsOneWidget);
  });

  testWidgets('没开备份位置时给出该怎么改，点开有 compose 片段', (tester) async {
    await _pump(tester, _FakeGatewayClient(storage: _missingStorage));

    expect(find.text('网关没有开备份位置'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('playlist-backup-storage')));
    await tester.pumpAndSettle();

    expect(find.text('开一个备份位置'), findsOneWidget);
    expect(find.textContaining('GATEWAY_DATA_DIR: /data'), findsOneWidget);
    expect(find.text('复制'), findsOneWidget);
  });

  testWidgets('目录写不进去时说权限', (tester) async {
    await _pump(tester, _FakeGatewayClient(storage: _brokenStorage));

    expect(find.text('备份位置写不进去'), findsOneWidget);
    expect(find.textContaining('权限'), findsWidgets);
  });
}

const _readyStorage = GatewayStorage(
  configured: true,
  writable: true,
  path: '/data/app-state',
  problem: '',
);

const _missingStorage = GatewayStorage(
  configured: false,
  writable: false,
  path: '',
  problem: '没有设置 GATEWAY_DATA_DIR，备份没地方存',
);

const _brokenStorage = GatewayStorage(
  configured: true,
  writable: false,
  path: '/data/app-state',
  problem: '建不出备份目录，多半是 /data 的权限',
);

Future<void> _pump(WidgetTester tester, _FakeGatewayClient client) async {
  // 这一页有三张卡，默认 800x600 会把「备份存在哪」挤出视口，
  // 点它会报 not hit test。给足高度，让整页都在可见区。
  await tester.binding.setSurfaceSize(const Size(430, 1800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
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
        home: const Scaffold(body: SafeArea(child: PlaylistBackupPage())),
      ),
    ),
  );
  // 页面挂载后会问一次 /healthz；固定推几帧，不用 pumpAndSettle
  // （备份控制器有自己的定时器，settle 会白等）。
  for (var frame = 0; frame < 6; frame++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

class _FakeGatewayConfigController extends GatewayConfigController {
  @override
  Future<GatewayConfig> build() async => _config;
}

class _FakeGatewayClient implements GatewayClient {
  _FakeGatewayClient({required this.storage});

  final GatewayStorage storage;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试里没有实现 ${invocation.memberName}');

  @override
  Future<GatewayHealth> health() async => GatewayHealth(
    status: 'ok',
    version: '0.6.4',
    upstreamReachable: true,
    upstreamStatusCode: 200,
    latencyMs: 12,
    authValid: true,
    authLastError: null,
    upstreamReason: null,
    storage: storage,
  );

  // 备份控制器挂载后会立刻读一次远端，不实现会让它进失败态、盖掉别的断言。
  @override
  Future<AppStateRecord> readAppState(String name) async =>
      AppStateRecord.empty;
}
