import '../../core/gateway/gateway_models.dart';
import '../../core/models/music_info.dart';
import '../../core/storage/favorite_store.dart';
import '../gateway/gateway_media.dart';
import '../player/queue_item.dart';

/// 把各种「歌的表示」转成一条收藏。
///
/// 关键点只有一个：**id 必须和播放队列用同一套规则**。
/// 否则收藏列表里点播放会生成一个对不上的队列项，红心也会在两处各亮一次。
/// 所以这里统一借 [QueueItem] 算 id，而不是各页面自己拼字符串。

FavoriteTrack? favoriteFromMusic(MusicInfo music) {
  final item = QueueItem.fromMusic(music);
  if (item == null) return null;
  return FavoriteTrack(
    id: item.id,
    title: music.name,
    artist: music.singer,
    album: music.albumName,
    sourceLabel: music.source.label,
    coverUrl: music.meta.picUrl,
    music: music,
    addedAt: DateTime.now(),
  );
}

FavoriteTrack? favoriteFromGatewayTrack(GatewayTrack track) {
  final music = gatewayTrackToMusicInfo(track);
  if (music == null) return null;
  return favoriteFromMusic(music);
}

FavoriteTrack? favoriteFromQueueItem(QueueItem item) {
  // 远程项直接用源引用；本地项没有 music 时靠 localPath 播放。
  return FavoriteTrack(
    id: item.id,
    title: item.title,
    artist: item.artist,
    album: item.album,
    sourceLabel: item.sourceLabel,
    coverUrl: item.coverUrl,
    localPath: item.localPath,
    music: item.music,
    addedAt: DateTime.now(),
  );
}

/// 收藏 → 队列项。收藏页点播放时用，保证和列表里其他入口走同一套队列规则。
QueueItem? queueItemFromFavorite(FavoriteTrack track) {
  final music = track.music;
  if (music != null) return QueueItem.fromMusic(music);
  final path = track.localPath;
  if (path == null || path.trim().isEmpty) return null;
  return QueueItem.fromLocalFile(
    id: track.id,
    title: track.title,
    artist: track.artist,
    album: track.album,
    sourceLabel: track.sourceLabel,
    path: path,
    coverUrl: track.coverUrl,
  );
}
