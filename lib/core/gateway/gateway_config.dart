import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../storage/settings_store.dart';

// 网关是 App 唯一的后端，配置独立于 AppSettings 存储：
//   - 地址放 SharedPreferences（非敏感，便于诊断时直接看）；
//   - 令牌放系统钥匙串（SecureStorage），与 WebDAV 密码同样的处理方式。
// 不塞进 AppSettings 是因为那份模型参与外观/歌单的 WebDAV 同步，
// 令牌跟着同步到其他设备既没必要也不安全。
const String _kGatewayBaseUrlKey = 'musicdl_gateway_base_url_v1';
const String _kGatewayTokenKey = 'musicdl_gateway_token_v1';

class GatewayConfig {
  const GatewayConfig({required this.baseUrl, required this.token});

  /// 已规范化：带协议、无末尾斜杠，例如 `https://mapi.shuxian.foo`。
  final String baseUrl;
  final String token;

  bool get isConfigured => baseUrl.isNotEmpty && token.isNotEmpty;

  GatewayConfig copyWith({String? baseUrl, String? token}) {
    return GatewayConfig(
      baseUrl: baseUrl ?? this.baseUrl,
      token: token ?? this.token,
    );
  }

  static const empty = GatewayConfig(baseUrl: '', token: '');
}

/// 钥匙串的最小抽象，方便测试替换（与 WebDavSecretStore 同形）。
abstract class GatewaySecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class FlutterGatewaySecretStore implements GatewaySecretStore {
  const FlutterGatewaySecretStore(this._storage);

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) async {
    try {
      return await _storage.read(key: key);
    } on MissingPluginException {
      // 单元测试与非移动宿主没有钥匙串插件。
      return null;
    }
  }

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class GatewayConfigStore {
  GatewayConfigStore(this._preferences, this._secrets);

  final SharedPreferences _preferences;
  final GatewaySecretStore _secrets;

  Future<GatewayConfig> load() async {
    return GatewayConfig(
      baseUrl: _preferences.getString(_kGatewayBaseUrlKey) ?? '',
      token: await _secrets.read(_kGatewayTokenKey) ?? '',
    );
  }

  Future<void> save(GatewayConfig config) async {
    await _preferences.setString(_kGatewayBaseUrlKey, config.baseUrl);
    if (config.token.isEmpty) {
      await _secrets.delete(_kGatewayTokenKey);
    } else {
      await _secrets.write(_kGatewayTokenKey, config.token);
    }
  }

  Future<void> clear() async {
    await _preferences.remove(_kGatewayBaseUrlKey);
    await _secrets.delete(_kGatewayTokenKey);
  }
}

final gatewaySecretStoreProvider = Provider<GatewaySecretStore>((ref) {
  return const FlutterGatewaySecretStore(FlutterSecureStorage());
});

final gatewayConfigStoreProvider = Provider<GatewayConfigStore>((ref) {
  return GatewayConfigStore(
    ref.watch(sharedPreferencesProvider),
    ref.watch(gatewaySecretStoreProvider),
  );
});

class GatewayConfigController extends AsyncNotifier<GatewayConfig> {
  @override
  Future<GatewayConfig> build() {
    return ref.read(gatewayConfigStoreProvider).load();
  }

  Future<void> save(GatewayConfig next) async {
    await ref.read(gatewayConfigStoreProvider).save(next);
    state = AsyncData(next);
  }

  Future<void> clear() async {
    await ref.read(gatewayConfigStoreProvider).clear();
    state = const AsyncData(GatewayConfig.empty);
  }
}

final gatewayConfigProvider =
    AsyncNotifierProvider<GatewayConfigController, GatewayConfig>(
      GatewayConfigController.new,
    );

/// 规范化用户填的网关地址：补协议、去末尾斜杠、拒绝带路径/查询的输入。
///
/// 用户往往直接从浏览器地址栏复制，可能带 `/`、`/player` 或多余空格；
/// 这里统一抹平，避免拼出 `https://host//api/...` 这种 404 地址。
///
/// 没写协议时不能一律补 https：自建网关常见形态就是 `IP:端口` 直连的
/// http 服务（没有域名也就没有证书），补成 https 会连不上。
/// 规则与 `normalizeBaseUrl` 一致：IP 字面量或带非 443 端口 → http。
String normalizeGatewayBaseUrl(String value) {
  var raw = value.trim();
  if (raw.isEmpty) throw const FormatException('请输入网关地址');
  if (!raw.contains('://')) {
    final probe = Uri.tryParse('http://$raw');
    final host = probe?.host ?? '';
    final port = (probe?.hasPort ?? false) ? probe!.port : null;
    final isIp = _isIpLiteral(host);
    final useHttp = isIp || (port != null && port != 443);
    raw = '${useHttp ? 'http' : 'https'}://$raw';
  }

  final uri = Uri.tryParse(raw);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw const FormatException('请输入有效的 HTTP 或 HTTPS 地址');
  }

  // 用户从自检页复制的地址常带 /player 后缀，去掉路径部分。
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
  ).toString();
}

bool _isIpLiteral(String host) {
  if (host.contains(':')) return true; // IPv6
  return RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host);
}
