import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/gateway/nas_library_index.dart';
import 'package:cy_shine_music/core/models/enums.dart';
import 'package:cy_shine_music/core/models/music_info.dart';

void main() {
  NasTrack track(String title, String artist, {int duration = 0}) => NasTrack(
    id: '$title-$artist',
    title: title,
    artist: artist,
    album: '',
    duration: duration,
  );

  MusicInfo music(String title, String artist, {String? interval}) =>
      MusicInfo(
        id: '$title-$artist',
        name: title,
        singer: artist,
        source: MusicSource.wy,
        interval: interval,
        meta: const MusicMeta(
          songId: '',
          albumName: '',
          qualitys: [],
          raw: {},
        ),
        raw: const {},
      );

  test('同一首歌：歌名与歌手相同即命中', () {
    final index = NasLibraryIndex.fromTracks([
      track('七里香', '周杰伦', duration: 299),
    ]);

    expect(index.containsMusic(music('七里香', '周杰伦', interval: '4:59')), isTrue);
  });

  test('忽略空格、大小写、全角与括号里的版本说明', () {
    final index = NasLibraryIndex.fromTracks([
      track('Hello (Live)', 'Adele', duration: 295),
      track('七里香（电视剧片尾曲）', '周杰伦', duration: 299),
    ]);

    expect(index.containsMusic(music('hello', 'ADELE', interval: '4:55')), isTrue);
    expect(index.containsMusic(music('七里香', '周杰伦', interval: '4:59')), isTrue);
  });

  test('合作曲：歌手一方包含另一方也算同一首', () {
    final index = NasLibraryIndex.fromTracks([
      track('千里之外', '周杰伦/费玉清', duration: 255),
    ]);

    expect(index.containsMusic(music('千里之外', '周杰伦', interval: '4:15')), isTrue);
  });

  test('同名不同版本：时长差得远就不算已存在', () {
    final index = NasLibraryIndex.fromTracks([
      track('晴天', '周杰伦', duration: 269),
    ]);

    expect(index.containsMusic(music('晴天', '周杰伦', interval: '4:29')), isTrue);
    expect(
      index.containsMusic(music('晴天', '周杰伦', interval: '6:10')),
      isFalse,
    );
  });

  test('同名不同歌手：不算同一首', () {
    final index = NasLibraryIndex.fromTracks([
      track('告白气球', '某翻唱歌手', duration: 212),
    ]);

    expect(index.containsMusic(music('告白气球', '周杰伦', interval: '3:32')), isFalse);
  });

  test('库里歌手未知时只看歌名与时长', () {
    final index = NasLibraryIndex.fromTracks([
      track('平凡之路', '未知歌手', duration: 306),
    ]);

    expect(index.containsMusic(music('平凡之路', '朴树', interval: '5:06')), isTrue);
  });

  test('没进过库的歌命中不到', () {
    final index = NasLibraryIndex.fromTracks([
      track('七里香', '周杰伦', duration: 299),
    ]);

    expect(index.containsMusic(music('夜曲', '周杰伦', interval: '3:45')), isFalse);
    expect(index.containsMusic(music('', '周杰伦')), isFalse);
  });

  test('提交入队后可以乐观标记为已在库', () {
    final index = NasLibraryIndex.fromTracks(const []);
    final added = index.withMusics([
      music('稻香', '周杰伦', interval: '3:43'),
    ]);

    expect(index.containsMusic(music('稻香', '周杰伦', interval: '3:43')), isFalse);
    expect(added.containsMusic(music('稻香', '周杰伦', interval: '3:43')), isTrue);
  });
}
