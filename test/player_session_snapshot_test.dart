import 'dart:convert';

import 'package:test/test.dart';

import 'package:cy_shine_music/core/models/music_info.dart';
import 'package:cy_shine_music/features/downloads/download_history_entry.dart';
import 'package:cy_shine_music/features/player/player_session_snapshot.dart';
import 'package:cy_shine_music/features/player/queue_item.dart';

void main() {
  group('PlayerSessionSnapshot', () {
    test('round-trips the complete persisted player state', () {
      final mutableMusic = _musicJson('song-1');
      final snapshot = PlayerSessionSnapshot(
        track: const PersistedPlayerTrack(
          id: 'wy:song-1:remote',
          kindCode: PersistedPlayerTrack.remoteKindCode,
          title: '当前歌曲',
          artist: '当前歌手',
          album: '当前专辑',
          sourceLabel: '网易云',
          qualityLabel: 'flac',
          coverUrl: 'https://example.com/cover.jpg',
        ),
        music: MusicInfo.fromJson(mutableMusic),
        qualityCode: 'flac',
        position: const Duration(seconds: 37),
        duration: const Duration(minutes: 4),
        queue: [_queueItem('queue-1'), _queueItem('queue-2')],
        queueIndex: 1,
        playbackModeCode: PlayerSessionSnapshot.shufflePlaybackModeCode,
      );

      (mutableMusic['meta'] as Map<String, dynamic>)['albumName'] = '已修改';
      final restored = PlayerSessionSnapshot.tryFromJson(
        jsonDecode(jsonEncode(snapshot.toJson())),
      );

      expect(restored, isNotNull);
      expect(restored!.version, PlayerSessionSnapshot.currentVersion);
      expect(restored.track.id, 'wy:song-1:remote');
      expect(restored.music?.id, 'song-1');
      expect(restored.music?.meta.albumName, '测试专辑');
      expect(restored.qualityCode, 'flac');
      expect(restored.position, const Duration(seconds: 37));
      expect(restored.duration, const Duration(minutes: 4));
      expect(restored.queue.map((entry) => entry.id), [
        'queue-1:local',
        'queue-2:local',
      ]);
      expect(restored.queueIndex, 1);
      expect(
        restored.playbackModeCode,
        PlayerSessionSnapshot.shufflePlaybackModeCode,
      );
    });

    test('rejects unknown versions and malformed current tracks', () {
      expect(
        PlayerSessionSnapshot.tryFromJson({
          'version': PlayerSessionSnapshot.currentVersion + 1,
          'track': _trackJson(),
        }),
        isNull,
      );
      expect(
        PlayerSessionSnapshot.tryFromJson({
          'version': PlayerSessionSnapshot.currentVersion,
          'track': {'id': '', 'kindCode': 'remote'},
        }),
        isNull,
      );
      expect(
        PlayerSessionSnapshot.tryFromJson({
          'version': PlayerSessionSnapshot.currentVersion,
          'track': {..._trackJson(), 'kindCode': 'unknown'},
        }),
        isNull,
      );
    });

    test('sanitizes transient numbers, modes, and corrupt queue rows', () {
      final restored = PlayerSessionSnapshot.tryFromJson({
        'version': PlayerSessionSnapshot.currentVersion,
        'track': _trackJson(),
        'music': {'id': 'song-1', 'unsupported': DateTime.utc(2026, 7, 27)},
        'positionMs': -200,
        'durationMs': 1000,
        'queue': [
          null,
          'not-a-map',
          {'id': ''},
          _queueItem('valid').toJson(),
          // 远程项但没有任何源引用，无法解析，应被丢弃
          {'id': 'broken:remote', 'kind': 'remote'},
        ],
        'queueIndex': 99,
        'playbackModeCode': 'future-mode',
      });

      expect(restored, isNotNull);
      expect(restored!.music, isNull);
      expect(restored.position, Duration.zero);
      expect(restored.duration, const Duration(seconds: 1));
      expect(restored.queue.map((entry) => entry.id), ['valid:local']);
      expect(restored.queueIndex, -1);
      expect(
        restored.playbackModeCode,
        PlayerSessionSnapshot.sequencePlaybackModeCode,
      );
    });

    test('migrates a v1 queue into queue items without losing the queue', () {
      final restored = PlayerSessionSnapshot.tryFromJson({
        'version': PlayerSessionSnapshot.legacyVersion,
        'track': _trackJson(),
        'music': _musicJson('song-1'),
        'positionMs': 5000,
        'durationMs': 60000,
        'queue': [
          // 有本地文件 → 本地项
          _legacyQueueEntryJson('old-1', savedPath: '/tmp/old-1.flac'),
          // 没有本地文件但有源信息 → 退成远程项，继续留在队列里
          _legacyQueueEntryJson('old-2'),
        ],
        'queueIndex': 1,
      });

      expect(restored, isNotNull);
      expect(restored!.version, PlayerSessionSnapshot.currentVersion);
      expect(restored.queue, hasLength(2));
      expect(restored.queue[0].isLocal, isTrue);
      expect(restored.queue[0].localPath, '/tmp/old-1.flac');
      expect(restored.queue[1].isLocal, isFalse);
      expect(restored.queue[1].music?.id, 'old-2');
      expect(restored.queueIndex, 1);
    });

    test('applies a checkpoint only to its matching track', () {
      final snapshot = PlayerSessionSnapshot(
        track: const PersistedPlayerTrack(
          id: 'track-a',
          kindCode: PersistedPlayerTrack.remoteKindCode,
          title: 'A',
          artist: '',
          album: '',
          sourceLabel: '',
          qualityLabel: '',
        ),
        position: const Duration(seconds: 5),
        duration: const Duration(seconds: 30),
      );
      final matching = PlayerSessionCheckpoint(
        trackId: 'track-a',
        position: const Duration(seconds: 19),
        duration: const Duration(seconds: 30),
      );
      final stale = PlayerSessionCheckpoint(
        trackId: 'track-b',
        position: const Duration(seconds: 25),
        duration: const Duration(seconds: 30),
      );

      expect(snapshot.applyCheckpoint(matching).position.inSeconds, 19);
      expect(snapshot.applyCheckpoint(stale).position.inSeconds, 5);
    });
  });

  group('PlayerSessionCheckpoint', () {
    test('rejects unknown versions and clamps position to duration', () {
      expect(
        PlayerSessionCheckpoint.tryFromJson({
          'version': PlayerSessionCheckpoint.currentVersion + 1,
          'trackId': 'track-a',
        }),
        isNull,
      );

      final checkpoint = PlayerSessionCheckpoint.tryFromJson({
        'version': PlayerSessionCheckpoint.currentVersion,
        'trackId': 'track-a',
        'positionMs': 9000,
        'durationMs': 4000,
      });
      expect(checkpoint?.position, const Duration(seconds: 4));
    });
  });
}

Map<String, dynamic> _trackJson() => const PersistedPlayerTrack(
  id: 'track-a',
  kindCode: PersistedPlayerTrack.remoteKindCode,
  title: 'A',
  artist: 'Artist',
  album: 'Album',
  sourceLabel: 'Source',
  qualityLabel: 'flac',
).toJson();

Map<String, dynamic> _musicJson(String id) => {
  'id': id,
  'name': '测试歌曲',
  'singer': '测试歌手',
  'source': 'wy',
  'interval': '04:00',
  'meta': {
    'songId': id,
    'albumName': '测试专辑',
    'qualitys': [
      {'type': 'flac'},
    ],
  },
};

QueueItem _queueItem(String id) => QueueItem(
  id: '$id:local',
  kind: QueueItemKind.localFile,
  title: '歌曲 $id',
  artist: '歌手',
  album: '专辑',
  sourceLabel: '网易云',
  qualityCode: 'flac',
  coverUrl: 'https://example.com/$id.jpg',
  localPath: '/tmp/$id.flac',
);

/// 旧版（v1）快照里队列行的真实形状，用于验证升级迁移。
Map<String, dynamic> _legacyQueueEntryJson(String id, {String? savedPath}) =>
    DownloadHistoryEntry(
      id: id,
      musicId: id,
      name: '歌曲 $id',
      singer: '歌手',
      albumName: '专辑',
      sourceCode: 'wy',
      qualityCode: 'flac',
      status: DownloadHistoryStatus.completed,
      createdAt: DateTime.utc(2026, 7, 27),
      savedPath: savedPath,
      musicJson: _musicJson(id),
    ).toJson();
