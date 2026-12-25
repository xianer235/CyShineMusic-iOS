import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'gateway_client.dart';
import 'gateway_config.dart';
import 'gateway_models.dart';

/// 当前令牌的身份与能力（`/api/me`）。
///
/// 只在配了网关时才有值。界面按能力决定入口显隐：
///   - 老网关没有 `/api/me`（404）：按主人全部能力处理，现有部署不受影响；
///   - 读取中或网络失败：`valueOrNull` 为 null，调用方按「有权限」处理，
///     避免老网关或临时断网把主人的入口全藏起来；
///   - 令牌被重置（401）：返回 null 并清掉缓存，错误由各请求自己的提示给出。
class GatewayIdentityController extends AsyncNotifier<GatewayIdentity?> {
  @override
  Future<GatewayIdentity?> build() async {
    final client = ref.watch(gatewayClientProvider);
    if (client == null) return null;
    try {
      return await client.me();
    } on GatewayException catch (error) {
      if (error.kind == GatewayErrorKind.notFound ||
          error.kind == GatewayErrorKind.notConfigured) {
        // 老网关没有 /api/me：保持主人全部能力的旧行为。
        return GatewayIdentity.ownerAll;
      }
      if (error.kind == GatewayErrorKind.unauthorized) {
        return null;
      }
      return GatewayIdentity.ownerAll;
    } catch (_) {
      // 测试假客户端（未实现 me）或意外异常都不该让整页入口消失。
      return GatewayIdentity.ownerAll;
    }
  }

  /// 主动刷一次（测试连接成功后、管理页改了能力后）。
  Future<GatewayIdentity?> refresh() async {
    ref.invalidateSelf();
    return future;
  }
}

final gatewayIdentityProvider =
    AsyncNotifierProvider<GatewayIdentityController, GatewayIdentity?>(
      GatewayIdentityController.new,
    );

/// 用一份尚未保存的配置探测身份（设置页「测试连接」用）。
Future<GatewayIdentity?> probeGatewayIdentity(GatewayConfig config) async {
  final client = GatewayClient(config);
  try {
    return await client.me();
  } on GatewayException catch (error) {
    if (error.kind == GatewayErrorKind.notFound) {
      return GatewayIdentity.ownerAll;
    }
    return null;
  } catch (_) {
    return null;
  } finally {
    client.close();
  }
}

/// 身份未知（未配置 / 读取中 / 老网关）时按「有权限」处理，保持旧行为。
bool _allows(GatewayIdentity? identity, String capability) {
  return identity == null || identity.has(capability);
}

extension GatewayCapabilityWidgetRef on WidgetRef {
  /// 当前令牌是否具备某项能力（见 [GatewayCapability]）。
  bool gatewayCan(String capability) =>
      _allows(watch(gatewayIdentityProvider).valueOrNull, capability);

  /// 当前网关写操作被收回的原因：返回给用户看的一句话，能写时返回 null。
  String? get gatewayWriteBlockReason => writeBlockReason(
    watch(gatewayIdentityProvider).valueOrNull,
  );
}

extension GatewayCapabilityProviderRef on Ref {
  bool gatewayCan(String capability) =>
      _allows(read(gatewayIdentityProvider).valueOrNull, capability);

  bool watchGatewayCan(String capability) =>
      _allows(watch(gatewayIdentityProvider).valueOrNull, capability);
}

/// 没有 `library-write` 时的统一说法；能写时返回 null。
String? writeBlockReason(GatewayIdentity? identity) {
  if (identity == null || identity.canLibraryWrite) return null;
  if (identity.serverReadOnly) {
    return '服务器开了只读模式，所有人都不能把歌曲存到服务器库';
  }
  return '当前身份是「${identity.displayLabel}」，没有把歌曲存到服务器库的权限';
}
