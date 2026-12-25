import 'package:cy_shine_music/core/api/dio_factory.dart';
import 'package:cy_shine_music/core/gateway/gateway_client.dart';
import 'package:cy_shine_music/core/gateway/gateway_config.dart';
import 'package:cy_shine_music/core/gateway/gateway_cover.dart';
import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/features/gateway/gateway_media.dart';
import 'package:flutter_test/flutter_test.dart';

/// 测试用固定令牌。期望值是用 Python 的 hmac/base64 独立算出来的，
/// 不是在 Dart 里复算一遍，避免算法写错时测试跟着一起错。
const _token = 'test-token';
const _baseUrl = 'https://gw.example.com';

// 这里只验证纯函数，不发请求；用 io 适配器是因为单元测试环境里
// 找不到 cupertino_http 的原生符号，和被测逻辑无关。
GatewayClient _client() => GatewayClient(
  const GatewayConfig(baseUrl: _baseUrl, token: _token),
  adapterMode: NetworkAdapterMode.io,
);

void main() {
  group('签名封面地址', () {
    test('在线曲目：按原始 url 计算 tk 并拼回网关地址', () {
      // 网关返回的就是这种 QueryEscape 过的路径。
      const path = '/api/cover?url=https%3A%2F%2Fimg.example.com%2Fa.jpg';

      expect(
        signedCoverUrl(_client(), path),
        '$_baseUrl$path&tk=3Xdp_PYUDAzl8VUGrkbU1a0Xw8xDOpS2ae635YutB0I&tk=9eueHDAXpg2ZY7iA3WPialmA9y-7zx37ha-TeKse2e8',
      );
    });

    test('NAS 本地曲目：按 id 计算 tk', () {
      const path = '/api/cover?id=abc123';

      expect(
        signedCoverUrl(_client(), path),
        '$_baseUrl$path&tk=q-s-9T2pLGAd3HdYcWM5pxT3ILwzb2Fw0E_94v1ZuRY&tk=HUu8Kf0TWUtdB3Eskxi2j2PJL3yLBQ0RpzYXLc9RNSg',
      );
    });

    test('先解码再签名：%20 与 + 两种空格写法结果一致', () {
      const encodedAsPercent =
          '/api/cover?url=https%3A%2F%2Fimg.example.com'
          '%2Fa%20b.jpg';
      const encodedAsPlus =
          '/api/cover?url=https%3A%2F%2Fimg.example.com%2Fa+b.jpg';

      // 旧签名在前（兼容老网关 q.Get 取值），新指纹签名在后。
      final expectedTks =
          'tk=M9sVloKs_dbxBFxvJNYU_xfnH102wXj2czR1dSwWTfs'
          '&tk=M2_cl-MT3rdRDHkZSlrEQBTyUDk3OJwrzxH5NALut6I';
      expect(signedCoverUrl(_client(), encodedAsPercent), endsWith(expectedTks));
      expect(signedCoverUrl(_client(), encodedAsPlus), endsWith(expectedTks));
    });

    test('没配置网关时返回 null', () {
      expect(signedCoverUrl(null, '/api/cover?id=abc123'), isNull);
    });

    test('不是封面接口时不动它', () {
      expect(signedCoverUrl(_client(), '/api/stream/abc'), isNull);
    });

    test('上游绝对地址原样返回：旧网关没转代理路径时也能显示封面', () {
      const remote = 'https://cdn.example.com/a.jpg';
      expect(signedCoverUrl(_client(), remote), remote);
      // 非 http(s) 的绝对地址不猜，继续用占位图。
      expect(signedCoverUrl(_client(), 'data:image/png;base64,AAAA'), isNull);
    });

    test('封面路径为空或没有 url/id 参数时返回 null', () {
      expect(signedCoverUrl(_client(), null), isNull);
      expect(signedCoverUrl(_client(), ''), isNull);
      expect(signedCoverUrl(_client(), '/api/cover'), isNull);
    });
  });

  group('转换曲目时的封面', () {
    const track = GatewayTrack(
      id: 'abc123',
      source: 'netease',
      title: '歌名',
      artist: '歌手',
      album: '专辑',
      duration: 200,
      coverPath: '/api/cover?url=https%3A%2F%2Fimg.example.com%2Fa.jpg',
    );

    test('传了签名地址就写进 picUrl，供播放页和锁屏卡片直接取图', () {
      final signed = signedCoverUrl(_client(), track.coverPath);
      final music = gatewayTrackToMusicInfo(track, artworkUrl: signed);

      expect(music, isNotNull);
      expect(music!.meta.picUrl, signed);
    });

    test('原始封面路径留在 raw 里，播放器可以自己再签一次', () {
      final music = gatewayTrackToMusicInfo(track);

      expect(music!.meta.picUrl, isNull);
      expect(music.raw['coverPath'], track.coverPath);
    });
  });
}
