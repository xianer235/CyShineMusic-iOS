import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/models/enums.dart';
import 'package:cy_shine_music/features/gateway/gateway_media.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('平台代码互转', () {
    test('网关代码映射到 App 平台', () {
      expect(musicSourceFromGateway('netease'), MusicSource.wy);
      expect(musicSourceFromGateway('qq'), MusicSource.tx);
      expect(musicSourceFromGateway('kugou'), MusicSource.kg);
      expect(musicSourceFromGateway('kuwo'), MusicSource.kw);
      expect(musicSourceFromGateway('migu'), MusicSource.mg);
      expect(musicSourceFromGateway('local'), MusicSource.nas);
    });

    // 未知平台宁可返回 null 让界面提示，也不要把酷狗的歌当成网易云去取地址。
    test('未知平台返回 null', () {
      expect(musicSourceFromGateway('spotify'), isNull);
    });

    test('App 平台反向映射回网关代码', () {
      expect(gatewaySourceCode(MusicSource.wy), 'netease');
      expect(gatewaySourceCode(MusicSource.mg), 'migu');
    });
  });

  group('音质推断', () {
    test('按码率数字推断', () {
      expect(qualityFromGatewayBitrate('320'), Quality.k320);
      expect(qualityFromGatewayBitrate('128'), Quality.k128);
      expect(qualityFromGatewayBitrate('192'), Quality.k192);
    });

    test('按格式名推断', () {
      expect(qualityFromGatewayBitrate('flac'), Quality.flac);
      expect(qualityFromGatewayBitrate('ape'), Quality.ape);
    });

    test('缺省按 320', () {
      expect(qualityFromGatewayBitrate(null), Quality.k320);
    });
  });

  group('网关曲目转 MusicInfo', () {
    test('extra 要带进 raw，播放地址签发需要它', () {
      const track = GatewayTrack(
        id: 'abc',
        source: 'netease',
        title: '歌名',
        artist: '歌手',
        album: '专辑',
        duration: 245,
        bitrate: '320',
        extra: <String, dynamic>{'songmid': 'xyz'},
      );

      final music = gatewayTrackToMusicInfo(track);
      expect(music, isNotNull);
      expect(music!.source, MusicSource.wy);
      expect(music.name, '歌名');
      expect(music.interval, '4:05');
      expect(music.bestQuality, Quality.k320);
      expect(music.raw['extra'], isA<Map<String, dynamic>>());
      expect((music.raw['extra'] as Map<String, dynamic>)['songmid'], 'xyz');
    });

    test('未知平台返回 null', () {
      const track = GatewayTrack(
        id: 'abc',
        source: 'spotify',
        title: '歌名',
        artist: '歌手',
        album: '',
        duration: 0,
      );
      expect(gatewayTrackToMusicInfo(track), isNull);
    });
  });
}
