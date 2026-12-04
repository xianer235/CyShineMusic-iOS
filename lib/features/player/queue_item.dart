import 'dart:io';

import '../../core/models/enums.dart';
import '../../core/models/music_info.dart';
import '../../core/models/track_key.dart';
import '../downloads/download_history_entry.dart';

/// 队列里的一项。
///
/// 关键设计：队列只存「怎么找到这首歌」，不存「这首歌此刻的地址」。
/// 远程歌曲的播放直链有有效期（几十分钟到几小时），一旦写进队列或快照，
/// 切回来或重启后就是 403。所以远程项保留 [MusicInfo] 源引用，播放时再解析。
///
/// 这也意味着 [QueueItem] 与 `PlayerTrack` 是两层：
/// - `QueueItem`：接下来要播什么（长期有效）
/// - `PlayerTrack`：引擎正在播的那个东西（含临时直链、封面字节）
class QueueItem {
  const QueueItem({
    required this.id,
    required this.kind,
    required this.title,
    required this.artist,
    required this.album,
    required this.sourceLabel,
    this.qualityCode,
    this.coverUrl,
    this.localPath,
    this.music,
  });

  /// 稳定标识，规则与 `PlayerTrack` 保持一致：
  /// - 本地：`<下载记录 id>:local`
  /// - 远程：`<音源 code>:<歌曲 id>:remote`
  ///
  /// 保持一致是为了让页面用 `track.id` 反查队列项时不需要额外映射。
  final String id;
  final QueueItemKind kind;
  final String title;
  final String artist;
  final String album;
  final String sourceLabel;
  final String? qualityCode;
  final String? coverUrl;
  final String? localPath;

  /// 远程项的音源引用；本地项可能为空。
  final MusicInfo? music;

  bool get isLocal => kind == QueueItemKind.localFile;

  /// 这一项是否还有播出来的可能。本地项要求路径存在，远程项要求有源引用。
  bool get isPlayable =>
      isLocal ? (localPath?.trim().isNotEmpty ?? false) : music != null;

  String get displayTitle => title.trim().isEmpty ? '未知歌曲' : title.trim();
  String get displayArtist => artist.trim().isEmpty ? '未知歌手' : artist.trim();

  /// 同一首歌曲在队列里出现多次是合法的（用户可能就想连着听两遍），
  /// 所以去重、定位一律用队列位置，不要用 [id] 当唯一键。
  bool sameTrackAs(QueueItem other) => id == other.id;

  /// 从下载记录构造。
  ///
  /// 有可用本地文件时优先走本地；文件被删或尚未落盘但有源信息时，退回远程流播，
  /// 这样「下载过但文件丢了」的歌不会直接从队列里消失。
  /// 两者都没有则返回 null，表示这一项无法播放。
  static QueueItem? fromHistory(
    DownloadHistoryEntry entry, {
    bool trustSavedPath = false,
  }) {
    final path = entry.savedPath?.trim();
    final hasLocalFile =
        path != null &&
        path.isNotEmpty &&
        (trustSavedPath || File(path).existsSync());
    if (hasLocalFile) {
      return QueueItem(
        id: localTrackKey(entry.id),
        kind: QueueItemKind.localFile,
        title: entry.name,
        artist: entry.singer,
        album: entry.albumName,
        sourceLabel: entry.source.label,
        qualityCode: entry.qualityCode,
        coverUrl: entry.picUrl,
        localPath: path,
        // 本地文件也要带源引用：内嵌歌词缺失时还要靠它回网关取歌词。
        // 序列化时不会写入本地项的 music（见 toJson），所以不增加快照体积。
        music: entry.musicInfo,
      );
    }
    final music = entry.musicInfo;
    if (music != null) {
      return fromMusic(music, quality: Quality.tryFromCode(entry.qualityCode));
    }
    return null;
  }

  /// 从音源结果构造远程项。返回 null 表示缺少必要标识，无法解析。
  static QueueItem? fromMusic(MusicInfo music, {Quality? quality}) {
    final musicId = music.id.trim();
    if (musicId.isEmpty) return null;
    return QueueItem(
      id: remoteTrackKey(music.source.code, musicId),
      kind: QueueItemKind.remote,
      title: music.name,
      artist: music.singer,
      album: music.albumName,
      sourceLabel: music.source.label,
      qualityCode: quality?.code ?? _firstQualityCode(music),
      coverUrl: music.meta.picUrl,
      music: music,
    );
  }

  /// 从「只有路径和元信息」的来源构造（本地收藏、离线缓存等）。
  ///
  /// 与 [fromHistory] 的区别是不依赖下载记录：收藏可能在下载记录被清掉之后
  /// 仍然存在，这时只能靠收藏自己存的路径和元信息恢复播放。
  static QueueItem? fromLocalFile({
    required String id,
    required String title,
    required String artist,
    required String album,
    required String sourceLabel,
    required String path,
    String? qualityCode,
    String? coverUrl,
    MusicInfo? music,
  }) {
    final localPath = path.trim();
    if (localPath.isEmpty || id.trim().isEmpty) return null;
    return QueueItem(
      id: id,
      kind: QueueItemKind.localFile,
      title: title,
      artist: artist,
      album: album,
      sourceLabel: sourceLabel,
      qualityCode: qualityCode,
      coverUrl: coverUrl,
      localPath: localPath,
      music: music,
    );
  }

  static String? _firstQualityCode(MusicInfo music) {
    final qualities = music.sortedQualities;
    return qualities.isEmpty ? null : qualities.first.type.code;
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind.name,
    'title': title,
    'artist': artist,
    'album': album,
    'sourceLabel': sourceLabel,
    if (qualityCode != null) 'quality': qualityCode,
    if (coverUrl != null) 'cover': coverUrl,
    if (localPath != null) 'localPath': localPath,
    // 本地项的源引用只在本次运行内有用（歌词兜底），重启后可从下载历史再取，
    // 写进快照会把每首几百字节的 musicJson 重复存一遍，不值得。
    if (!isLocal && music != null) 'music': music!.toJson(),
  };

  /// 反序列化。任何一条坏数据只丢这一项，不影响整个队列。
  static QueueItem? fromJson(Map<String, dynamic> json) {
    final id = (json['id'] as String?)?.trim();
    if (id == null || id.isEmpty) return null;
    final kind = (json['kind'] as String?) == QueueItemKind.localFile.name
        ? QueueItemKind.localFile
        : QueueItemKind.remote;
    final musicJson = json['music'];
    MusicInfo? music;
    if (musicJson is Map) {
      try {
        music = MusicInfo.fromJson(Map<String, dynamic>.from(musicJson));
      } catch (_) {
        music = null;
      }
    }
    final item = QueueItem(
      id: id,
      kind: kind,
      title: json['title'] as String? ?? '',
      artist: json['artist'] as String? ?? '',
      album: json['album'] as String? ?? '',
      sourceLabel: json['sourceLabel'] as String? ?? '',
      qualityCode: json['quality'] as String?,
      coverUrl: json['cover'] as String?,
      localPath: json['localPath'] as String?,
      music: music,
    );
    return item.isPlayable ? item : null;
  }

  @override
  String toString() => 'QueueItem($id, ${kind.name}, $title)';
}

enum QueueItemKind { localFile, remote }
