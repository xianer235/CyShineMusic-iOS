import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/core/storage/favorite_store.dart';
import 'package:cy_shine_music/core/sync/favorites_backup_controller.dart';

/// 两台设备合并收藏备份：同 id 取最近收藏的那份、删除靠墓碑、本机路径不上传。
/// 与歌单备份（playlist_backup_merge.dart）同一套规则，只是条目换成了收藏。
FavoriteTrack _favorite(String id, {DateTime? addedAt, String? localPath}) {
  return FavoriteTrack(
    id: id,
    title: id,
    artist: '歌手',
    album: '专辑',
    sourceLabel: '本机',
    addedAt: addedAt ?? DateTime.utc(2026, 1, 2),
    localPath: localPath,
  );
}

FavoritesBackupPayload _payload(
  List<FavoriteTrack> tracks, {
  Map<String, DateTime> deleted = const {},
}) {
  return FavoritesBackupPayload(tracks: tracks, deleted: deleted);
}

void main() {
  test('服务器上还没有备份时把本地整份推上去', () {
    final merge = mergeFavoritesBackup(
      local: _payload([_favorite('a')]),
      remote: null,
    );

    expect(merge.push, isTrue);
    expect(merge.writeLocal, isFalse);
    expect(merge.tracks.map((t) => t.id), ['a']);
  });

  test('远端独有的收藏会被拉下来，按最近收藏排前面', () {
    final merge = mergeFavoritesBackup(
      local: _payload([_favorite('a', addedAt: DateTime.utc(2026, 1, 1))]),
      remote: _payload([_favorite('b', addedAt: DateTime.utc(2026, 2, 1))]),
    );

    expect(merge.tracks.map((t) => t.id), ['b', 'a']);
    expect(merge.writeLocal, isTrue);
    expect(merge.push, isTrue);
  });

  test('两边都有同一条时留最近收藏的那份', () {
    final local = _favorite('a', addedAt: DateTime.utc(2026, 3, 1));
    final remote = _favorite('a', addedAt: DateTime.utc(2026, 1, 1));
    // 用不同的标题区分留下的是哪一份。
    final olderRemote = FavoriteTrack(
      id: remote.id,
      title: '旧标题',
      artist: remote.artist,
      album: remote.album,
      sourceLabel: remote.sourceLabel,
      addedAt: remote.addedAt,
    );

    final merge = mergeFavoritesBackup(
      local: _payload([local]),
      remote: _payload([olderRemote]),
    );

    expect(merge.tracks.single.title, 'a');
    expect(merge.writeLocal, isFalse);
    expect(merge.push, isTrue);
  });

  test('对端删掉的收藏不会因为并集又冒出来', () {
    final deletedAt = DateTime.utc(2026, 3, 1);
    final merge = mergeFavoritesBackup(
      local: _payload([
        _favorite('a', addedAt: DateTime.utc(2026, 1, 1)),
        _favorite('b', addedAt: DateTime.utc(2026, 1, 1)),
      ]),
      remote: _payload(
        [_favorite('b', addedAt: DateTime.utc(2026, 1, 1))],
        deleted: {'a': deletedAt},
      ),
    );

    expect(merge.tracks.map((t) => t.id), ['b']);
    expect(merge.writeLocal, isTrue);
    expect(merge.deleted['a'], deletedAt);
  });

  test('删除之后又收藏回来：新的收藏时间晚于墓碑就保留', () {
    final deletedAt = DateTime.utc(2026, 2, 1);
    final readded = _favorite('a', addedAt: DateTime.utc(2026, 3, 1));
    final merge = mergeFavoritesBackup(
      local: _payload([readded]),
      remote: _payload(const [], deleted: {'a': deletedAt}),
    );

    expect(merge.tracks.map((t) => t.id), ['a']);
  });

  test('上传的备份不带本机文件路径；合并写回时补回本机路径', () {
    final local = _favorite('a', localPath: '/var/mobile/a.mp3');
    final json = _payload([local]).toJson();
    final uploaded = (json['favorites'] as List).single as Map;
    expect(uploaded.containsKey('localPath'), isFalse);

    // 远端那份没有 localPath，本机还有文件，合并后应补回。
    final remoteTrack = _favorite('a');
    final merge = mergeFavoritesBackup(
      local: _payload(const []),
      remote: _payload([remoteTrack]),
      localPaths: {'a': '/var/mobile/a.mp3'},
    );
    expect(merge.tracks.single.localPath, '/var/mobile/a.mp3');
  });

  test('服务器返回的数据版本不对或坏掉时当没有备份处理', () {
    expect(FavoritesBackupPayload.tryDecode(null), isNull);
    expect(FavoritesBackupPayload.tryDecode('oops'), isNull);
    expect(
      FavoritesBackupPayload.tryDecode({'schemaVersion': 99, 'favorites': []}),
      isNull,
    );

    final decoded = FavoritesBackupPayload.tryDecode({
      'schemaVersion': 1,
      'favorites': [
        {'id': 'a', 'addedAt': 1000},
        {'id': 'a', 'addedAt': 2000}, // 重复 id 只留第一条
        {'id': '', 'addedAt': 3000}, // 坏数据跳过
      ],
      'deleted': {'x': 5000},
    });
    expect(decoded, isNotNull);
    expect(decoded!.tracks.map((t) => t.id), ['a']);
    expect(decoded.deleted['x'], DateTime.fromMillisecondsSinceEpoch(5000, isUtc: true));
  });
}
