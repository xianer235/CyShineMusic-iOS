import 'package:cy_shine_music/core/models/enums.dart';
import 'package:cy_shine_music/core/models/music_info.dart';
import 'package:cy_shine_music/core/services/file_naming.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FileNaming.build', () {
    test('拼成「歌手 - 歌名」并保留扩展名', () {
      expect(FileNaming.build(_music(), 'flac'), '周杰伦 - 晴天.flac');
    });

    test('歌名为空时用「未知歌曲」占位，不留空标题', () {
      final music = _music(name: '');
      expect(FileNaming.build(music, 'mp3'), '周杰伦 - 未知歌曲.mp3');
    });

    test('没有歌手时只用歌名', () {
      expect(FileNaming.build(_music(singer: ''), 'mp3'), '晴天.mp3');
    });

    test('非法字符替换成下划线', () {
      expect(
        FileNaming.build(_music(name: '晴天/Live'), 'mp3'),
        '周杰伦 - 晴天_Live.mp3',
      );
    });
  });

  group('FileNaming.resolvedOrBuild', () {
    test('音源给的名字含歌名时直接采用', () {
      expect(
        FileNaming.resolvedOrBuild(_music(), 'mp3', '周杰伦 - 晴天.mp3'),
        '周杰伦 - 晴天.mp3',
      );
    });

    test('音源给的名字只有歌手时仍按音源命名（命名权归音源）', () {
      // 音源可能给出拼音、英文或平台自定义名，这里不猜它是不是"丢标题"。
      // 真正的「下载后只剩歌手」发生在网关入队（上游只认 name 字段），
      // 已在 gateway 侧修复，不该用文件名规则兜。
      expect(FileNaming.resolvedOrBuild(_music(), 'mp3', '周杰伦.mp3'), '周杰伦.mp3');
    });

    test('没有建议名时走自建逻辑', () {
      expect(
        FileNaming.resolvedOrBuild(_music(), 'flac', null),
        '周杰伦 - 晴天.flac',
      );
    });

    test('建议名带路径时只取最后一段', () {
      expect(
        FileNaming.resolvedOrBuild(_music(), 'mp3', '/tmp/a/周杰伦 - 晴天.mp3'),
        '周杰伦 - 晴天.mp3',
      );
    });
  });
}

MusicInfo _music({String name = '晴天', String singer = '周杰伦'}) {
  return MusicInfo(
    id: 's1',
    name: name,
    singer: singer,
    source: MusicSource.wy,
    interval: '4:29',
    meta: const MusicMeta(
      songId: 's1',
      albumName: '叶惠美',
      qualitys: [QualityOption(type: Quality.k320)],
      raw: <String, dynamic>{},
    ),
    raw: const <String, dynamic>{},
  );
}
