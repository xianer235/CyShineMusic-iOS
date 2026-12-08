import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/models/enums.dart';
import '../downloads/download_history_entry.dart';
import '../downloads/download_history_store.dart';
import '../offline/offline_models.dart';
import 'playlist_models.dart';

class ResolvedPlaylistTrack {
  const ResolvedPlaylistTrack({
    required this.track,
    required this.queueEntry,
    this.localEntry,
  });

  final PlaylistTrack track;
  final DownloadHistoryEntry? localEntry;
  final DownloadHistoryEntry? queueEntry;

  bool get canDownload => localEntry == null && track.musicInfo != null;
}

class LocalHistoryIndex {
  /// - [history]：下载历史（用户主动「存到手机」的那批）。
  /// - [offline]：离线索引（从服务器库挑下来、可随时删的那批）。
  /// - [documentsPath]：应用文档目录，用来把离线条目的相对路径拼成绝对路径。
  ///   没拿到就跳过离线这一层，等它到位再重建即可。
  ///
  /// 为什么要两层：歌单只存「引用」，不存文件。用户加入歌单后再把这首下成
  /// 离线副本时，歌单本身并不知道 —— 只查下载历史的话，明明手机里躺着这份
  /// 文件，点播放还是去网关要地址。两处都查才是真的「有本地文件就放本地」：
  /// 少一次解析、断网也能听。
  LocalHistoryIndex(
    List<DownloadHistoryEntry> history, {
    List<OfflineEntry> offline = const <OfflineEntry>[],
    String? documentsPath,
  }) {
    for (final entry in history) {
      final path = entry.savedPath?.trim();
      if (!entry.isCompleted ||
          path == null ||
          path.isEmpty ||
          !_pathExists(path)) {
        continue;
      }
      final musicKey = _musicKey(entry.sourceCode, entry.musicId);
      if (musicKey != null) {
        _byMusic.putIfAbsent(musicKey, () => entry);
      }
    }
    if (documentsPath != null && documentsPath.isNotEmpty) {
      for (final entry in offline) {
        if (entry.trackId.trim().isEmpty) continue;
        final musicKey = _musicKey(entry.source, entry.trackId);
        if (musicKey == null) continue;
        _offlineByMusic.putIfAbsent(
          musicKey,
          () => p.join(documentsPath, entry.relativePath),
        );
      }
    }
  }

  final Map<String, DownloadHistoryEntry> _byMusic = {};
  final Map<String, String> _offlineByMusic = {};
  final Map<String, bool> _pathExistence = {};

  DownloadHistoryEntry? resolve(PlaylistTrack track, String playlistId) {
    final direct = track.toDownloadHistoryEntry(playlistId: playlistId);
    final directPath = direct?.savedPath?.trim();
    if (direct != null &&
        directPath != null &&
        directPath.isNotEmpty &&
        _pathExists(directPath)) {
      return direct;
    }
    final musicKey = _musicKey(track.sourceCode, track.musicId);
    if (musicKey == null) return null;
    final fromHistory = _byMusic[musicKey];
    if (fromHistory != null) return fromHistory;
    final offlinePath = _offlineByMusic[musicKey];
    if (offlinePath != null && _pathExists(offlinePath)) {
      return _entryFromOfflineFile(track, playlistId, offlinePath);
    }
    return null;
  }

  /// 离线副本伪装成一条「已完成的下载记录」：播放器只认 `savedPath`，
  /// 队列、高亮、行尾状态都沿用同一套判断，不需要给离线单开一条链路。
  DownloadHistoryEntry _entryFromOfflineFile(
    PlaylistTrack track,
    String playlistId,
    String path,
  ) {
    return DownloadHistoryEntry(
      id: 'playlist:$playlistId:${track.identityKey}',
      musicId: track.musicId,
      name: track.name,
      singer: track.singer,
      albumName: track.albumName,
      sourceCode: track.sourceCode,
      qualityCode: track.qualityCode,
      status: DownloadHistoryStatus.completed,
      createdAt: DateTime.fromMillisecondsSinceEpoch(0),
      savedPath: path,
      picUrl: track.picUrl,
      musicJson: track.musicJson,
    );
  }

  bool _pathExists(String path) {
    final key = normalizePlaylistPath(path);
    return _pathExistence.putIfAbsent(key, () => File(path).existsSync());
  }

  static String? _musicKey(String sourceCode, String musicId) {
    final source = sourceCode.trim().toLowerCase();
    final id = musicId.trim();
    if (source.isEmpty || source == MusicSource.all.code || id.isEmpty) {
      return null;
    }
    return '$source\u0000$id';
  }
}
