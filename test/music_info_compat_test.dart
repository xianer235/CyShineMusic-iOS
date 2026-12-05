import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/gateway/gateway_track_mapper.dart';
import 'package:cy_shine_music/core/models/enums.dart';
import 'package:cy_shine_music/core/models/music_info.dart';
import 'package:cy_shine_music/core/music_sources/music_source_runtime.dart';
import 'package:cy_shine_music/core/sdk/internal/builders.dart';
import 'package:cy_shine_music/features/downloads/download_history_entry.dart';
import 'package:cy_shine_music/features/player/queue_item.dart';
import 'package:cy_shine_music/features/playlists/playlist_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('legacy musicInfo compatibility', () {
    test('keeps Kuwo songmid and quality maps flat', () {
      final old = toOldMusicInfoJson(
        _music(source: MusicSource.kw, songId: '987654'),
      );

      _expectCommonShape(old, source: 'kw', songId: '987654');
    });

    test('keeps Kugou top-level and per-quality hashes', () {
      final old = toOldMusicInfoJson(
        _music(source: MusicSource.kg, songId: 2468, hash: 'TRACK_HASH'),
      );

      _expectCommonShape(old, source: 'kg', songId: 2468);
      expect(old['hash'], 'TRACK_HASH');
      expect((old['types'] as List).first, {
        'type': '128k',
        'size': '1024',
        'hash': 'HASH_128',
      });
      expect((old['_types'] as Map)['flac'], {
        'size': '4096',
        'hash': 'HASH_FLAC',
      });
    });

    test('keeps QQ mids, numeric songId, and albumMid', () {
      final old = toOldMusicInfoJson(
        _music(
          source: MusicSource.tx,
          songId: '001MID',
          strMediaMid: 'MEDIA_MID',
          metaId: 112233,
          albumMid: 'ALBUM_MID',
        ),
      );

      _expectCommonShape(old, source: 'tx', songId: '001MID');
      expect(old['strMediaMid'], 'MEDIA_MID');
      expect(old['songId'], 112233);
      expect(old['albumMid'], 'ALBUM_MID');
    });

    test('uses the selected QQ quality version MID for source resolution', () {
      final old = toOldMusicInfoJson(
        _music(
          source: MusicSource.tx,
          songId: '001MID',
          strMediaMid: 'BASE_MEDIA_MID',
          flacMediaInfo: 'VERSION_MEDIA_MID',
        ),
        quality: Quality.flac,
      );

      expect(old['strMediaMid'], 'VERSION_MEDIA_MID');
      expect((old['_types'] as Map)['flac'], {
        'size': '4096',
        'hash': 'HASH_FLAC',
        'mediaInfo': 'VERSION_MEDIA_MID',
      });
    });

    test('keeps numeric NetEase songmid', () {
      final old = toOldMusicInfoJson(
        _music(source: MusicSource.wy, songId: 99887766),
      );

      _expectCommonShape(old, source: 'wy', songId: 99887766);
      expect(old['songmid'], isA<int>());
    });

    test('keeps Migu copyright and lyric URLs', () {
      final old = toOldMusicInfoJson(
        _music(
          source: MusicSource.mg,
          songId: 'MG_SONG',
          copyrightId: 'COPYRIGHT',
          lrcUrl: 'https://example.test/song.lrc',
          mrcUrl: 'https://example.test/song.mrc',
          trcUrl: 'https://example.test/song.trc',
        ),
      );

      _expectCommonShape(old, source: 'mg', songId: 'MG_SONG');
      expect(old['copyrightId'], 'COPYRIGHT');
      expect(old['lrcUrl'], 'https://example.test/song.lrc');
      expect(old['mrcUrl'], 'https://example.test/song.mrc');
      expect(old['trcUrl'], 'https://example.test/song.trc');
    });
  });

  group('落盘的歌曲信息能完整转回来', () {
    test('网关曲目 toJson 带齐 id / 歌名 / 音源，且保留 extra', () {
      final music = _gatewayMusic();
      final json = music.toJson();

      expect(json['id'], 's1');
      expect(json['name'], '晴天');
      expect(json['singer'], '周杰伦');
      expect(json['source'], MusicSource.wy.code);
      expect(json['extra'], {'songmid': 'abc'});

      final restored = MusicInfo.fromJson(json);
      expect(restored.id, 's1');
      expect(restored.name, '晴天');
      expect(restored.singer, '周杰伦');
      expect(restored.source, MusicSource.wy);
      expect(restored.albumName, '叶惠美');
      expect(restored.bestQuality, Quality.k320);
      expect(restored.raw['extra'], {'songmid': 'abc'});
    });

    test('歌单曲目经 toQueueEntry 后仍有可播队列项', () {
      final track = PlaylistTrack.fromMusicInfo(_gatewayMusic());
      final entry = track.toQueueEntry(playlistId: 'p1');

      expect(entry, isNotNull);
      expect(entry!.musicId, 's1');
      expect(entry.musicInfo?.id, 's1');
      final item = QueueItem.fromHistory(entry);
      expect(item, isNotNull);
      expect(item!.isPlayable, isTrue);
      expect(item.music?.raw['extra'], {'songmid': 'abc'});
    });

    test('老版本只存了原始片段时按记录字段补齐', () {
      // 修复前 toJson 只吐出 {extra, album}，已经存到磁盘的就是这个样子。
      const legacyJson = <String, dynamic>{
        'extra': {'songmid': 'abc'},
        'album': '叶惠美',
        'coverPath': '/api/cover?url=x',
      };

      final track = PlaylistTrack(
        musicId: 's1',
        name: '晴天',
        singer: '周杰伦',
        albumName: '叶惠美',
        sourceCode: MusicSource.wy.code,
        qualityCode: Quality.k320.code,
        musicJson: legacyJson,
      );
      final entry = track.toQueueEntry(playlistId: 'p1');

      expect(entry, isNotNull);
      final music = entry!.musicInfo;
      expect(music, isNotNull);
      expect(music!.id, 's1');
      expect(music.name, '晴天');
      expect(music.singer, '周杰伦');
      expect(music.source, MusicSource.wy);
      expect(music.meta.albumName, '叶惠美');
      expect(music.bestQuality, Quality.k320);
      expect(music.raw['extra'], {'songmid': 'abc'});
      expect(QueueItem.fromHistory(entry), isNotNull);
    });

    test('下载记录里的老数据同样补齐', () {
      final entry = DownloadHistoryEntry(
        id: 'h1',
        musicId: 's1',
        name: '晴天',
        singer: '周杰伦',
        albumName: '叶惠美',
        sourceCode: MusicSource.wy.code,
        qualityCode: Quality.k320.code,
        status: DownloadHistoryStatus.completed,
        createdAt: DateTime.fromMillisecondsSinceEpoch(0),
        musicJson: const <String, dynamic>{'extra': {'songmid': 'abc'}},
      );

      expect(entry.musicInfo?.id, 's1');
      expect(QueueItem.fromHistory(entry), isNotNull);
    });

    test('没有源信息时不凭空造一首可在线播放的歌', () {
      final track = PlaylistTrack(
        musicId: 's1',
        name: '晴天',
        singer: '周杰伦',
        albumName: '叶惠美',
        sourceCode: MusicSource.wy.code,
        qualityCode: Quality.k320.code,
      );

      expect(track.musicInfo, isNull);
      expect(track.toQueueEntry(playlistId: 'p1'), isNull);
    });
  });

  test(
    'runtime sends the flat compatibility object to the native bridge',
    () async {
      const channel = MethodChannel('test/music_source_runtime');
      Map<Object?, Object?>? resolveArguments;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'resolve') {
              resolveArguments = Map<Object?, Object?>.from(
                call.arguments as Map,
              );
              return <String, dynamic>{
                'url': 'https://audio.example.test/song.mp3',
              };
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final runtime = MusicSourceRuntime(Dio(), channel: channel);
      final music = _music(
        source: MusicSource.kg,
        songId: 1357,
        hash: 'REAL_HASH',
      );
      final resolved = await runtime.resolve(
        music: music,
        quality: Quality.flac,
      );

      expect(resolved.url, 'https://audio.example.test/song.mp3');
      expect(resolveArguments?['source'], 'kg');
      expect(resolveArguments?['quality'], 'flac');
      final old = Map<Object?, Object?>.from(
        resolveArguments?['musicInfo'] as Map,
      );
      expect(old['songmid'], 1357);
      expect(old['hash'], 'REAL_HASH');
      expect(old, isNot(contains('meta')));
      expect(old, isNot(contains('id')));
    },
  );
}

MusicInfo _gatewayMusic() {
  final music = gatewayTrackToMusicInfo(
    const GatewayTrack(
      id: 's1',
      source: 'netease',
      title: '晴天',
      artist: '周杰伦',
      album: '叶惠美',
      duration: 269,
      extra: {'songmid': 'abc'},
      coverPath: '/api/cover?url=x',
      bitrate: '320',
    ),
  );
  return music!;
}

MusicInfo _music({
  required MusicSource source,
  required Object songId,
  String? hash,
  String? strMediaMid,
  String? flacMediaInfo,
  Object? metaId,
  String? albumMid,
  String? copyrightId,
  String? lrcUrl,
  String? mrcUrl,
  String? trcUrl,
}) {
  return buildMusicInfo(
    name: 'Test Song',
    singer: 'Test Artist',
    source: source,
    songId: songId,
    interval: '03:30',
    albumName: 'Test Album',
    albumId: 42,
    picUrl: 'https://example.test/cover.jpg',
    qualitys: [
      const QualityOption(type: Quality.k128, size: '1024', hash: 'HASH_128'),
      QualityOption(
        type: Quality.flac,
        size: '4096',
        hash: 'HASH_FLAC',
        mediaInfo: flacMediaInfo,
      ),
    ],
    hash: hash,
    strMediaMid: strMediaMid,
    metaId: metaId,
    albumMid: albumMid,
    copyrightId: copyrightId,
    lrcUrl: lrcUrl,
    mrcUrl: mrcUrl,
    trcUrl: trcUrl,
  );
}

void _expectCommonShape(
  Map<String, dynamic> old, {
  required String source,
  required Object songId,
}) {
  expect(old['name'], 'Test Song');
  expect(old['singer'], 'Test Artist');
  expect(old['source'], source);
  expect(old['songmid'], songId);
  expect(old['interval'], '03:30');
  expect(old['albumName'], 'Test Album');
  expect(old['albumId'], 42);
  expect(old['img'], 'https://example.test/cover.jpg');
  expect(old['types'], isA<List<dynamic>>());
  expect(old['_types'], isA<Map<String, dynamic>>());
  expect(old['typeUrl'], isEmpty);
  expect(old, isNot(contains('meta')));
  expect(old, isNot(contains('id')));
}
