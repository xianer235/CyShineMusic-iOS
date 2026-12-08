import 'dart:convert';

import '../../features/playlists/playlist_models.dart';

/// 服务器上的那份歌单备份长什么样，以及两台设备怎么合并。
///
/// 为什么不是「谁的时间新就用谁」：那样在手机上新建一个歌单、另一台设备
/// 刚好也上传了，新歌单就被整份盖掉了。这里按**歌单逐条**合并：同名 id
/// 取更新时间较新的一份，两边独有的都留下。
///
/// 删除必须单独记：逐条合并是「取并集」，用户删掉的歌单会被对端又送回来。
/// 所以每删一个就在 `deleted` 里留一条墓碑（删除时间），合并时以时间为准 ——
/// 墓碑比歌单新就真的删，歌单比墓碑新说明删完又编辑过，留着。
class PlaylistBackupPayload {
  const PlaylistBackupPayload({
    required this.playlists,
    this.deleted = const {},
  });

  final List<LocalPlaylist> playlists;

  /// 歌单 id → 删除时间。
  final Map<String, DateTime> deleted;

  static const int schemaVersion = 1;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'schemaVersion': schemaVersion,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'playlists': portablePlaylistRows(playlists),
      'deleted': <String, int>{
        for (final entry in deleted.entries)
          entry.key: entry.value.toUtc().millisecondsSinceEpoch,
      },
    };
  }

  String encode() => jsonEncode(toJson());

  /// 服务器返回的 data 解不出来就当没有备份，不抛错 ——
  /// 备份坏了不该让 App 连歌单都打不开，下一次上传会覆盖成新的。
  static PlaylistBackupPayload? tryDecode(Object? data) {
    final json = _asMap(data);
    if (json == null) return null;
    if (json['schemaVersion'] != schemaVersion) return null;

    final playlists = <LocalPlaylist>[];
    final seen = <String>{};
    final rawPlaylists = json['playlists'];
    if (rawPlaylists is List) {
      for (final item in rawPlaylists) {
        final playlist = LocalPlaylist.tryFromJson(item);
        if (playlist != null && seen.add(playlist.id)) playlists.add(playlist);
      }
    }

    final deleted = <String, DateTime>{};
    final rawDeleted = json['deleted'];
    if (rawDeleted is Map) {
      for (final entry in rawDeleted.entries) {
        final id = entry.key.toString();
        final ms = entry.value;
        final value = ms is int ? ms : int.tryParse('$ms');
        if (value == null || value <= 0) continue;
        deleted[id] = DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
      }
    }
    return PlaylistBackupPayload(playlists: playlists, deleted: deleted);
  }
}

class PlaylistBackupMerge {
  const PlaylistBackupMerge({
    required this.playlists,
    required this.deleted,
    required this.writeLocal,
    required this.push,
  });

  /// 合并后的歌单（已排除墓碑）。
  final List<LocalPlaylist> playlists;
  final Map<String, DateTime> deleted;

  /// 合并结果与本地不同 → 要写回本地。
  final bool writeLocal;

  /// 合并结果与服务器那份不同 → 要推上去。
  final bool push;
}

/// 把本地的和服务器上的合到一份。
PlaylistBackupMerge mergePlaylistBackup({
  required PlaylistBackupPayload local,
  PlaylistBackupPayload? remote,
}) {
  if (remote == null) {
    return PlaylistBackupMerge(
      playlists: local.playlists,
      deleted: local.deleted,
      writeLocal: false,
      push: true,
    );
  }

  final deleted = <String, DateTime>{...local.deleted};
  for (final entry in remote.deleted.entries) {
    final mine = deleted[entry.key];
    if (mine == null || entry.value.isAfter(mine)) {
      deleted[entry.key] = entry.value;
    }
  }

  bool tombstoned(LocalPlaylist playlist) {
    final at = deleted[playlist.id];
    // 编辑时间晚于删除时间：删完又编辑过，以编辑为准，不算删。
    return at != null && !playlist.updatedAt.isAfter(at);
  }

  final byId = <String, LocalPlaylist>{};
  for (final playlist in remote.playlists) {
    if (tombstoned(playlist)) continue;
    byId[playlist.id] = playlist;
  }
  for (final playlist in local.playlists) {
    if (tombstoned(playlist)) continue;
    final existing = byId[playlist.id];
    if (existing == null || playlist.updatedAt.isAfter(existing.updatedAt)) {
      byId[playlist.id] = playlist;
    }
  }

  final playlists = byId.values.toList()
    ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

  return PlaylistBackupMerge(
    playlists: List<LocalPlaylist>.unmodifiable(playlists),
    deleted: deleted,
    writeLocal:
        !_samePlaylists(local.playlists, playlists) ||
        !_sameDeleted(local.deleted, deleted),
    push:
        !_samePlaylists(remote.playlists, playlists) ||
        !_sameDeleted(remote.deleted, deleted),
  );
}

/// 只比「可移植的部分」：同一份歌单在两台手机上，本地文件行本来就不同，
/// 拿它参与比较会导致每次同步都判定「变了」，白传一遍。
bool _samePlaylists(
  List<LocalPlaylist> left,
  List<LocalPlaylist> right,
) {
  final a = left.map(_signature).toSet();
  final b = right.map(_signature).toSet();
  return a.length == b.length && a.containsAll(b);
}

String _signature(LocalPlaylist playlist) {
  final tracks = [
    for (final track in playlist.tracks)
      if (track.musicInfo != null) track.identityKey,
  ]..sort();
  return '${playlist.id}|${playlist.name}|'
      '${playlist.updatedAt.toUtc().millisecondsSinceEpoch}|${tracks.join(',')}';
}

bool _sameDeleted(Map<String, DateTime> left, Map<String, DateTime> right) {
  if (left.length != right.length) return false;
  for (final entry in left.entries) {
    final other = right[entry.key];
    if (other == null) return false;
    if (other.toUtc().millisecondsSinceEpoch !=
        entry.value.toUtc().millisecondsSinceEpoch) {
      return false;
    }
  }
  return true;
}

Map<String, dynamic>? _asMap(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    try {
      return Map<String, dynamic>.from(value);
    } catch (_) {
      return null;
    }
  }
  return null;
}
