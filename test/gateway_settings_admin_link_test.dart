import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/gateway/gateway_client.dart';
import 'package:cy_shine_music/core/gateway/gateway_config.dart';
import 'package:cy_shine_music/core/gateway/gateway_identity.dart';
import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/features/settings/gateway_settings_page.dart';

const _config = GatewayConfig(baseUrl: 'https://gateway.test', token: 'token');
const _urlLauncherChannel = MethodChannel('plugins.flutter.io/url_launcher');

const _guestIdentity = GatewayIdentity(
  name: 'xiaoming',
  role: 'guest',
  capabilities: {GatewayCapability.read},
  serverReadOnly: false,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('主人的身份卡显示「打开管理页」，点击打开网关 /admin', (tester) async {
    final launched = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _urlLauncherChannel,
      (call) async {
        if (call.method == 'launch') {
          final args = (call.arguments as Map).cast<String, Object?>();
          launched.add(args['url'] as String);
          return true;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _urlLauncherChannel,
        null,
      ),
    );
    await _pumpPage(tester, identity: GatewayIdentity.ownerAll);

    final button = find.byKey(const ValueKey('gateway-open-admin'));
    expect(button, findsOneWidget);
    expect(find.text('打开管理页'), findsOneWidget);

    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(launched, ['https://gateway.test/admin']);
  });

  testWidgets('游客身份卡没有管理页入口，仍显示令牌说明', (tester) async {
    await _pumpPage(tester, identity: _guestIdentity);

    expect(find.byKey(const ValueKey('gateway-open-admin')), findsNothing);
    expect(find.textContaining('令牌由主人在网关管理页生成'), findsOneWidget);
  });

  testWidgets('iPad / 宽屏下设置内容居中限宽 640，输入框不被拉满全屏', (tester) async {
    await _pumpPage(
      tester,
      identity: GatewayIdentity.ownerAll,
      viewport: const Size(1024, 768),
    );

    final list = find.byType(ListView);
    expect(tester.getSize(list).width, 640);
    expect(tester.getCenter(list).dx, 512);
  });
}

Future<void> _pumpPage(
  WidgetTester tester, {
  required GatewayIdentity identity,
  Size viewport = const Size(430, 1800),
}) async {
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      gatewayConfigProvider.overrideWith(_FakeGatewayConfigController.new),
      gatewayClientProvider.overrideWithValue(_FakeGatewayClient()),
      gatewayIdentityProvider.overrideWith(
        () => _StubIdentityController(identity),
      ),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: Scaffold(body: GatewaySettingsPage())),
    ),
  );
  await tester.pumpAndSettle();
}

class _FakeGatewayConfigController extends GatewayConfigController {
  @override
  Future<GatewayConfig> build() async => _config;
}

class _StubIdentityController extends GatewayIdentityController {
  _StubIdentityController(this.identity);

  final GatewayIdentity identity;

  @override
  Future<GatewayIdentity?> build() async => identity;
}

class _FakeGatewayClient implements GatewayClient {
  @override
  GatewayConfig get config => _config;

  @override
  String get baseUrl => _config.baseUrl;

  @override
  Map<String, String> get imageHeaders => const <String, String>{};

  @override
  Future<GatewayHealth> health() async => const GatewayHealth(
    status: 'ok',
    version: '0.6.6',
    upstreamReachable: true,
    upstreamStatusCode: 200,
    latencyMs: 12,
    authValid: true,
    authLastError: null,
    upstreamReason: null,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试里没有实现 ${invocation.memberName}');
}
