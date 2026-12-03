import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/gateway/gateway_track_mapper.dart';
import 'package:cy_shine_music/core/models/enums.dart';
import 'package:cy_shine_music/core/models/music_info.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('musicInfoToGatewayTrack', () {
    test('平台歌曲能还原成入队所需的形状', () {
      final music = _music();
      final track = musicInfoToGatewayTrack(music);

      expect(track, isNotNull);
      expect(track!.id, 's1');
      // 入队要用上游平台代码，不是 App 的 wy/kg。
      expect(track.source, 'netease');
      expect(track.title, '晴天');
      expect(track.artist, '周杰伦');
      expect(track.album, '叶惠美');
      expect(track.duration, 269);
      expect(track.extra, {'songmid': 'abc'});
      expect(track.coverPath, '/api/cover?url=x');
    });

    test('NAS 与本地的歌不能提交给上游', () {
      expect(musicInfoToGatewayTrack(_music(source: MusicSource.nas)), isNull);
      expect(musicInfoToGatewayTrack(_music(source: MusicSource.all)), isNull);
    });

    test('没有平台 id 时返回 null，避免提交一首必然失败的任务', () {
      expect(musicInfoToGatewayTrack(_music(id: '  ')), isNull);
    });

    test('缺封面与 extra 时不写脏值', () {
      final track = musicInfoToGatewayTrack(
        _music(raw: const <String, dynamic>{}),
      );
      expect(track, isNotNull);
      expect(track!.coverPath, isNull);
      expect(track.extra, isEmpty);
    });
  });

  group('gatewayDurationSeconds', () {
    test('m:ss 转秒', () {
      expect(gatewayDurationSeconds('4:29'), 269);
      expect(gatewayDurationSeconds('0:07'), 7);
    });

    test('空值与异常值返回 0', () {
      expect(gatewayDurationSeconds(null), 0);
      expect(gatewayDurationSeconds(''), 0);
      expect(gatewayDurationSeconds('abc'), 0);
      expect(gatewayDurationSeconds('1:2:3'), 0);
    });
  });
}

MusicInfo _music({
  String id = 's1',
  MusicSource source = MusicSource.wy,
  Map<String, dynamic>? raw,
}) {
  return MusicInfo(
    id: id,
    name: '晴天',
    singer: '周杰伦',
    source: source,
    interval: '4:29',
    meta: const MusicMeta(
      songId: 's1',
      albumName: '叶惠美',
      qualitys: [QualityOption(type: Quality.k320)],
      raw: <String, dynamic>{},
    ),
    raw:
        raw ??
        const <String, dynamic>{
          'extra': {'songmid': 'abc'},
          'album': '叶惠美',
          'coverPath': '/api/cover?url=x',
        },
  );
}
