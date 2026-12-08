import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/core/sync/playlist_backup_merge.dart';
import 'package:cy_shine_music/features/playlists/playlist_models.dart';

/// 两台设备合并歌单备份时的规则：逐条取新的、两边独有的都留、删除靠墓碑。
///
/// 这里刻意用「没有曲目的歌单」：合并只看 id、名字、更新时间，跟歌单里装了
/// 什么歌无关；带上曲目反而会让断言被序列化细节带偏。
LocalPlaylist _playlist(String id, {DateTime? updatedAt}) {
  return LocalPlaylist(
    id: id,
    name: id,
    tracks: const [],
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: updatedAt ?? DateTime.utc(2026, 1, 2),
  );
}

PlaylistBackupPayload _payload(
  List<LocalPlaylist> playlists, {
  Map<String, DateTime> deleted = const {},
}) {
  return PlaylistBackupPayload(playlists: playlists, deleted: deleted);
}

void main() {
  test('服务器上还没有备份时把本地整份推上去', () {
    final merge = mergePlaylistBackup(
      local: _payload([_playlist('a')]),
      remote: null,
    );

    expect(merge.push, isTrue);
    expect(merge.writeLocal, isFalse);
    expect(merge.playlists.map((p) => p.id), ['a']);
  });

  test('远端独有的歌单会被拉下来', () {
    final merge = mergePlaylistBackup(
      local: _payload([_playlist('a')]),
      remote: _payload([
        _playlist('a'),
        _playlist('b'),
      ]),
    );

    expect(merge.playlists.map((p) => p.id), ['a', 'b']);
    expect(merge.writeLocal, isTrue);
  });

  test('同一份歌单取更新时间较新的那一份', () {
    final local = _playlist('a', updatedAt: DateTime.utc(2026, 3, 1));
    final remote = _playlist('a', updatedAt: DateTime.utc(2026, 3, 5));

    final merge = mergePlaylistBackup(
      local: _payload([local]),
      remote: _payload([remote]),
    );

    expect(merge.playlists.single.id, 'a');
    expect(merge.playlists.single.updatedAt, DateTime.utc(2026, 3, 5));
    expect(merge.writeLocal, isTrue);
  });

  test('本地较新时不把远端的旧版本拉回来', () {
    final local = _playlist('a', updatedAt: DateTime.utc(2026, 3, 5));
    final remote = _playlist('a', updatedAt: DateTime.utc(2026, 3, 1));

    final merge = mergePlaylistBackup(
      local: _payload([local]),
      remote: _payload([remote]),
    );

    expect(merge.playlists.single.updatedAt, DateTime.utc(2026, 3, 5));
    expect(merge.writeLocal, isFalse);
    expect(merge.push, isTrue);
  });

  test('对端删掉的歌单不会因为并集又冒出来', () {
    final local = _playlist('gone', updatedAt: DateTime.utc(2026, 2, 1));
    final merge = mergePlaylistBackup(
      local: _payload([_playlist('keep'), local]),
      remote: _payload(
        [_playlist('keep')],
        deleted: {'gone': DateTime.utc(2026, 2, 2)},
      ),
    );

    expect(merge.playlists.map((p) => p.id), ['keep']);
    expect(merge.writeLocal, isTrue);
    expect(merge.deleted.containsKey('gone'), isTrue);
  });

  test('删完又编辑过的歌单以编辑为准', () {
    final edited = _playlist('a', updatedAt: DateTime.utc(2026, 2, 5));
    final merge = mergePlaylistBackup(
      local: _payload([edited]),
      remote: _payload(
        const [],
        deleted: {'a': DateTime.utc(2026, 2, 2)},
      ),
    );

    expect(merge.playlists.map((p) => p.id), ['a']);
  });

  test('两边完全一致时既不写本地也不上传', () {
    final merge = mergePlaylistBackup(
      local: _payload([_playlist('a')]),
      remote: _payload([_playlist('a')]),
    );

    expect(merge.writeLocal, isFalse);
    expect(merge.push, isFalse);
  });

  test('服务器返回的内容解不出来时当成没有备份', () {
    expect(PlaylistBackupPayload.tryDecode(null), isNull);
    expect(PlaylistBackupPayload.tryDecode('不是 JSON'), isNull);
    expect(
      PlaylistBackupPayload.tryDecode({'schemaVersion': 99, 'playlists': []}),
      isNull,
    );
  });

  test('墓碑时间在编码解码后保持不变', () {
    final payload = _payload(
      [_playlist('a')],
      deleted: {'b': DateTime.utc(2026, 4, 5, 6, 7, 8)},
    );
    final decoded = PlaylistBackupPayload.tryDecode(payload.toJson())!;
    expect(
      decoded.deleted['b']!.toUtc(),
      DateTime.utc(2026, 4, 5, 6, 7, 8),
    );
    expect(decoded.playlists.single.id, 'a');
  });
}
