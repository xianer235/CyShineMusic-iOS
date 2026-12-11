import '../gateway/gateway_models.dart';
import '../models/enums.dart';
import '../models/leaderboard_info.dart';
import '../models/lyric_info.dart';
import '../models/music_info.dart';
import '../models/playlist_info.dart';
import '../models/playlist_summary.dart';
import '../models/search_category.dart';
import '../models/search_response.dart';

/// 探索类数据能力的统一入口。
///
/// 前端只依赖这个接口，不关心数据来自哪里：
///   - 配了网关：`GatewayMusicBackend`，全部经网关向 music-dl 要数据；
///   - 没配网关：`MusicApi`，沿用底座自带的各平台 SDK（保留离线/自建源场景）。
///
/// 这样改前端时只需要面对一套方法签名，不会再出现「首页一套、网关页一套」
/// 的两套音源逻辑。
abstract interface class MusicBackend {
  Future<SearchResponse> searchMusic({
    required String keyword,
    required MusicSource source,
    int page = 1,
    int limit = 30,
  });

  /// 搜索专辑 / 歌单。
  ///
  /// 只有网关能搜这两类：底座自带的各平台 SDK 只做单曲搜索。
  /// 没配网关时 [MusicApi] 直接报错，界面据此提示。
  Future<GatewayCollectionPage> searchCollections({
    required String keyword,
    required MusicSource source,
    required SearchCategory category,
    int page = 1,
  });

  Future<List<String>> searchTip({
    required String keyword,
    required MusicSource source,
    int limit = 8,
  });

  Future<PlaylistInfo> parsePlaylist({
    required String input,
    MusicSource source = MusicSource.all,
    int? maxTracks,
  });

  Future<List<PlaylistSummary>> featuredPlaylists({
    required MusicSource source,
    int page = 1,
    int limit = 20,
    String? categoryId,
  });

  Future<List<LeaderboardSummary>> getLeaderboards(MusicSource source);

  Future<LeaderboardSummary> getLeaderboardPreview(
    LeaderboardSummary board, {
    int limit = 3,
  });

  Future<PlaylistInfo> getLeaderboard({
    required MusicSource source,
    required String boardId,
    int? maxTracks,
  });

  /// 专辑详情（曲目 + 封面）。
  ///
  /// 只有网关能取：底座自带的各平台 SDK 没有专辑详情接口，
  /// 没配网关时 [MusicApi] 直接抛错，界面据此提示去设置网关。
  Future<PlaylistInfo> getAlbum({
    required MusicSource source,
    required String albumId,
    int? maxTracks,
  });

  Future<LyricInfo> getLyric({required MusicInfo musicInfo});

  Future<String?> getPicUrl({
    required MusicInfo musicInfo,
    bool preferCached = true,
  });
}

/// 数据层直接给界面看的错误。
///
/// 界面统一 `e.toString()` 展示，所以这里刻意不加类名前缀——
/// 用户不该看到 `GatewayException(...)` 这种字样。
class MusicBackendException implements Exception {
  const MusicBackendException(this.message);

  final String message;

  @override
  String toString() => message;
}
