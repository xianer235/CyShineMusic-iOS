import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../gateway/gateway_client.dart';
import '../gateway/gateway_models.dart';
import '../models/enums.dart';
import '../models/leaderboard_info.dart';
import '../models/lyric_info.dart';
import '../models/music_info.dart';
import '../models/playlist_info.dart';
import '../models/playlist_summary.dart';
import '../models/search_category.dart';
import '../models/search_response.dart';
import '../sdk/leaderboard_sdk.dart';
import '../sdk/music_sdk.dart' as sdk;
import '../sdk/playlist_catalog_sdk.dart';
import '../sdk/playlist_sdk.dart';
import '../storage/settings_store.dart';
import 'gateway_music_backend.dart';
import 'music_backend.dart';

/// 底座自带的本地实现：直接请求五个平台的 SDK。
///
/// 没配置网关时用它；配置了网关后由 [GatewayMusicBackend] 接管，
/// 两者对前端暴露同一套 [MusicBackend] 方法。
class MusicApi implements MusicBackend {
  MusicApi({
    Iterable<MusicSource> enabledSearchSources = kDefaultEnabledSearchSources,
    Iterable<MusicSource> searchSourceOrder = kDefaultDiscoverySourceOrder,
  }) : _enabledSearchSources = Set<MusicSource>.unmodifiable(
         enabledSearchSources,
       ),
       _searchSourceOrder = List<MusicSource>.unmodifiable(searchSourceOrder);

  final Set<MusicSource> _enabledSearchSources;
  final List<MusicSource> _searchSourceOrder;

  // Local: hits each music platform directly. There is no CancelToken here —
  // the aggregator and 5 platform SDKs don't thread it through to SdkHttp, so
  // accepting one at this layer would be misleading. Callers that need
  // "discard stale response" semantics should track requests by identity.
  @override
  Future<SearchResponse> searchMusic({
    required String keyword,
    required MusicSource source,
    int page = 1,
    int limit = 30,
  }) async {
    final result = await sdk.MusicSdkAggregator.search(
      keyword: keyword,
      source: source,
      enabledSources: _enabledSearchSources,
      sourceOrder: _searchSourceOrder,
      page: page,
      limit: limit,
    );
    return SearchResponse(
      list: result.list,
      page: result.page,
      limit: result.limit,
      allPage: result.allPage,
      total: result.total,
      source: result.source,
    );
  }

  /// 底座自带的各平台 SDK 没有「搜专辑 / 搜歌单」入口，只做单曲搜索。
  ///
  /// 这里明确报错，而不是悄悄返回空列表：界面要的是「为什么没有结果」的
  /// 答案，静默空列表会让用户以为专辑真的不存在。
  @override
  Future<GatewayCollectionPage> searchCollections({
    required String keyword,
    required MusicSource source,
    required SearchCategory category,
    int page = 1,
  }) async {
    throw const MusicBackendException('搜索专辑和歌单需要先在「音乐网关」里填好地址和令牌');
  }

  // Local: parallel tip from each platform with round-robin merge.
  @override
  Future<List<String>> searchTip({
    required String keyword,
    required MusicSource source,
    int limit = 8,
  }) {
    return sdk.MusicSdkAggregator.tip(
      keyword: keyword,
      source: source,
      enabledSources: _enabledSearchSources,
      sourceOrder: _searchSourceOrder,
      limit: limit,
    );
  }

  // Local: parses public playlists from all five platforms on-device.
  // Playback and download URL resolution are handled by MusicUrlResolver.
  @override
  Future<PlaylistInfo> parsePlaylist({
    required String input,
    MusicSource source = MusicSource.all,
    int? maxTracks,
  }) {
    return PlaylistSdk.parse(
      input: input,
      source: source,
      maxTracks: maxTracks,
    );
  }

  @override
  Future<List<PlaylistSummary>> featuredPlaylists({
    required MusicSource source,
    int page = 1,
    int limit = 20,
    String? categoryId,
  }) {
    return PlaylistCatalogSdk.featured(
      source,
      page: page,
      limit: limit,
      categoryId: categoryId,
    );
  }

  @override
  Future<List<LeaderboardSummary>> getLeaderboards(MusicSource source) async {
    return LeaderboardSdk.boards(source);
  }

  @override
  Future<LeaderboardSummary> getLeaderboardPreview(
    LeaderboardSummary board, {
    int limit = 3,
  }) {
    return LeaderboardSdk.preview(board, limit: limit);
  }

  @override
  Future<PlaylistInfo> getLeaderboard({
    required MusicSource source,
    required String boardId,
    int? maxTracks,
  }) {
    return LeaderboardSdk.get(
      source: source,
      boardId: boardId,
      maxTracks: maxTracks,
    );
  }

  // 专辑详情只有网关提供：各平台 SDK 没有这个能力，也没必要为它单独接一套。
  @override
  Future<PlaylistInfo> getAlbum({
    required MusicSource source,
    required String albumId,
    int? maxTracks,
  }) {
    throw const MusicBackendException('专辑详情需要先在设置里连接音乐网关');
  }

  // Local: direct call to the platform lyric API for each source.
  @override
  Future<LyricInfo> getLyric({required MusicInfo musicInfo}) {
    return sdk.MusicSdkAggregator.getLyric(musicInfo);
  }

  // Local: returns the picUrl already on the MusicInfo (faster path), or
  // hits the source-specific cover endpoint.
  @override
  Future<String?> getPicUrl({
    required MusicInfo musicInfo,
    bool preferCached = true,
  }) {
    return sdk.MusicSdkAggregator.getPicUrl(
      musicInfo,
      preferCached: preferCached,
    );
  }
}

/// 探索数据入口。配了网关就全走网关（数据源统一为 music-dl），
/// 没配网关时保留底座原有的平台 SDK，避免没部署网关时 App 直接不可用。
final musicApiProvider = Provider<MusicBackend>((ref) {
  final enabledSearchSources = ref.watch(
    settingsProvider.select((settings) => settings.enabledSearchSources),
  );
  final searchSourceOrder = ref.watch(
    settingsProvider.select((settings) => settings.discoverySourceOrder),
  );
  final gateway = ref.watch(gatewayClientProvider);
  if (gateway != null) {
    return GatewayMusicBackend(
      client: gateway,
      enabledSearchSources: enabledSearchSources,
      searchSourceOrder: searchSourceOrder,
    );
  }
  return MusicApi(
    enabledSearchSources: enabledSearchSources,
    searchSourceOrder: searchSourceOrder,
  );
});

String describeDioError(Object error) {
  if (error is DioException) {
    final response = error.response?.data;
    if (response is Map && response['message'] is String) {
      return response['message'] as String;
    }
    if (error.type == DioExceptionType.connectionTimeout) return '连接超时';
    if (error.type == DioExceptionType.receiveTimeout) return '接收超时';
    if (error.type == DioExceptionType.sendTimeout) return '发送超时';
    if (error.type == DioExceptionType.connectionError) return '无法连接到服务器';
    if (error.type == DioExceptionType.cancel) return '请求已取消';
    if (error.message != null && error.message!.isNotEmpty) {
      return error.message!;
    }
    return '请求失败';
  }
  return error.toString();
}
