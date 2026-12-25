import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'gateway_client.dart';

/// 网关封面签名用的固定派生标签，必须与网关代码里的常量一致。
///
/// 签名密钥不是直接用 `GATEWAY_TOKEN`，而是再派生一层：
/// 这样即使某个接口的签名被算法分析，也拿不到网关令牌本身。
const _coverKeyLabel = 'musicdl-gateway/cover/v1';

/// 给网关返回的封面代理路径补上查询参数签名，得到不带请求头也能访问的地址。
///
/// 播放页和系统锁屏卡片取图时都带不了 `Authorization`
/// （`Image.network` / `MPMediaItemArtwork` 没有放请求头的地方），
/// 所以网关对 `/api/cover` 也支持 `tk` 查询参数签名，和音频流的
/// `/api/stream/{token}` 是同一个思路。
///
/// [coverPath] 是网关列表/播放接口里的 `cover` 字段，形如：
///   - `/api/cover?url=https%3A%2F%2Fimg.example.com%2Fa.jpg`
///   - `/api/cover?id=<曲目id>`（NAS 本地曲目）
///
/// 网关没配置、路径为空、或不是封面接口时返回 null，调用方继续用占位图。
String? signedCoverUrl(GatewayClient? client, String? coverPath) {
  if (client == null) return null;
  final path = coverPath?.trim();
  if (path == null || path.isEmpty) return null;

  final uri = Uri.tryParse(path);
  if (uri == null) return null;
  // 上游封面有时是绝对地址（比如旧版网关没转成代理路径）。
  // 这种地址没法签名，但直接拿去加载仍比显示空占位图好，原样返回。
  if (uri.hasScheme || uri.hasAuthority) {
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'http' || scheme == 'https') ? path : null;
  }
  // 网关自己的其它相对路径不参与签名。
  if (uri.path != '/api/cover') return null;

  // 注意：这里必须用**解码后**的原始地址/曲目 id 参与签名。
  // 网关拼路径时做过 QueryEscape，直接拿编码串去算 HMAC 会对不上。
  final rawUrl = uri.queryParameters['url']?.trim();
  final rawId = uri.queryParameters['id']?.trim();
  final message = switch ((rawUrl, rawId)) {
    (final String url, _) when url.isNotEmpty => 'url:$url',
    (_, final String id) when id.isNotEmpty => 'id:$id',
    _ => null,
  };
  if (message == null) return null;

  // 同时带两种签名，兼容新旧网关与多用户：
  //   - 旧签名：用令牌原文派生，老网关只认这个（且它的 `q.Get("tk")`
  //     只取第一个值，所以旧签名必须排前面）；
  //   - 新签名：用令牌的 SHA-256 指纹派生，网关不保存游客令牌明文，
  //     只能靠指纹验证。新网关会逐个校验所有 tk，任意一个通过即可。
  final legacyTk = _coverToken(client.config.token, message);
  final fingerprintTk = _coverToken(
    _tokenFingerprint(client.config.token),
    message,
  );
  // 路径是网关自己编码好的，直接接 `&tk=` 就行；重编码一次没有好处。
  return '${client.baseUrl}$path&tk=$legacyTk&tk=$fingerprintTk';
}

/// 令牌的 SHA-256 指纹（小写 hex），与网关 `sign.TokenHash` 一致。
String _tokenFingerprint(String token) {
  return sha256.convert(utf8.encode(token)).toString();
}

/// tk = base64url( HMAC-SHA256(coverKey, message) )，去掉末尾 `=` 填充。
///
/// [secret] 是派生密钥的原文：旧签名传令牌原文，新签名传令牌指纹。
/// 网关用的是 Go 的 `base64.RawURLEncoding`，标准 base64url 多出来的
/// 一个或两个 `=` 会让签名对不上。
String _coverToken(String secret, String message) {
  final coverKey = Hmac(
    sha256,
    utf8.encode(_coverKeyLabel),
  ).convert(utf8.encode(secret)).bytes;
  final digest = Hmac(sha256, coverKey).convert(utf8.encode(message)).bytes;
  return base64Url.encode(digest).replaceAll('=', '');
}
