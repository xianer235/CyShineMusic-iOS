import '../gateway/gateway_client.dart';
import '../gateway/gateway_cover.dart';
import '../gateway/gateway_models.dart';
import '../gateway/gateway_track_mapper.dart';
import '../models/enums.dart';
import '../models/leaderboard_info.dart';
import '../models/lyric_info.dart';
import '../models/music_info.dart';
import '../models/playlist_info.dart';
import '../models/playlist_summary.dart';
import '../models/search_category.dart';
import '../models/search_response.dart';
import '../sdk/music_sdk.dart' as sdk;
import '../sdk/playlist_catalog_sdk.dart';
import '../sdk/playlist_sdk.dart';
import 'music_backend.dart';

/// 配置了网关时的数据实现：探索类请求全部经网关向 music-dl 要数据。
///
/// 为什么搜索/榜单/歌单必须走这里，而不是继续用各平台 SDK：
/// 网关播放时需要上游解析出来的 `extra`（QQ 的 mid、酷狗的 hash 等），
/// 直连 SDK 拿到的歌没有这个字段，交给网关播放会缺参数。数据从网关来，
/// 播放链路才能原样喂回去。
///
/// 推荐/分类（[featuredPlaylists]）仍是本地 SDK：它只是封面墙，
/// 点进详情才会请求网关；分类 id 与现有 tab 强绑定，等前端改造时一起统一。
class GatewayMusicBackend implements MusicBackend {
  GatewayMusicBackend({
    required GatewayClient client,
    required Iterable<MusicSource> enabledSearchSources,
    required Iterable<MusicSource> searchSourceOrder,
  }) : _client = client,
       _enabledSearchSources = Set<MusicSource>.unmodifiable(
         enabledSearchSources,
       ),
       _searchSourceOrder = List<MusicSource>.unmodifiable(searchSourceOrder);

  final GatewayClient _client;
  final Set<MusicSource> _enabledSearchSources;
  final List<MusicSource> _searchSourceOrder;

  @override
  Future<SearchResponse> searchMusic({
    required String keyword,
    required MusicSource source,
    int page = 1,
    int limit = 30,
  }) async {
    final targets = _searchTargets(source);
    if (targets.isEmpty) {
      return SearchResponse(
        list: const <MusicInfo>[],
        page: page,
        limit: limit,
        allPage: page,
        total: 0,
        source: source,
      );
    }
    final result = await _guard(
      () => _client.searchPage(
        query: keyword,
        sources: targets.map(gatewaySourceCode).toList(growable: false),
        page: page,
        pageSize: limit,
      ),
    );
    return SearchResponse(
      list: _toMusicInfos(result.songs),
      page: result.page,
      limit: result.pageSize,
      allPage: result.totalPages,
      total: result.total,
      source: source,
    );
  }

  @override
  Future<GatewayCollectionPage> searchCollections({
    required String keyword,
    required MusicSource source,
    required SearchCategory category,
    int page = 1,
  }) async {
    final targets = _searchTargets(source);
    if (targets.isEmpty) return GatewayCollectionPage.empty;
    return _guard(
      () => _client.searchCollections(
        query: keyword,
        type: category.code,
        sources: targets.map(gatewaySourceCode).toList(growable: false),
        page: page,
      ),
    );
  }

  /// 搜索联想仍然用本地 SDK：网关没有对应接口，而且它只是补全提示，
  /// 不参与播放与入库，不构成"两套音源"。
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

  @override
  Future<PlaylistInfo> parsePlaylist({
    required String input,
    MusicSource source = MusicSource.all,
    int? maxTracks,
  }) async {
    // 链接/ID 的识别仍由底座完成（纯字符串解析，不联网），
    // 拿到平台与 id 后再向网关要曲目。
    final target = PlaylistSdk.parseTarget(input, source: source);
    if (target == null) {
      throw const MusicBackendException('无法识别歌单链接或 ID');
    }
    final result = await _guard(
      () => _client.playlistDetail(
        source: gatewaySourceCode(target.source),
        id: target.id,
        page: 1,
        pageSize: _pageSize(maxTracks),
      ),
    );
    return PlaylistInfo(
      id: target.id,
      // 老版本网关不返回歌单名；界面多半还有列表页带过来的摘要，
      // 这里只做可读兜底，不让标题空着。
      name: result.name.isNotEmpty ? result.name : '${target.source.label}歌单',
      source: target.source,
      tracks: _toMusicInfos(result.songs),
      coverUrl: signedCoverUrl(_client, result.coverPath),
      creator: result.creator.isEmpty ? null : result.creator,
      trackCount: result.total,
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
    if (!source.isPlatform) return const <LeaderboardSummary>[];
    final groups = await _guard(_client.toplists);
    final code = gatewaySourceCode(source);
    for (final group in groups) {
      if (group.source != code) continue;
      return [
        for (final item in group.items)
          if (item.id.isNotEmpty)
            LeaderboardSummary(
              id: '${source.code}__${item.id}',
              boardId: item.id,
              name: item.name,
              source: source,
              coverUrl: signedCoverUrl(_client, item.coverPath),
              updateFrequency: item.updateFrequency,
            ),
      ];
    }
    return const <LeaderboardSummary>[];
  }

  @override
  Future<LeaderboardSummary> getLeaderboardPreview(
    LeaderboardSummary board, {
    int limit = 3,
  }) async {
    final result = await _guard(
      () => _client.toplistDetail(
        source: gatewaySourceCode(board.source),
        id: board.boardId,
        name: board.name,
        page: 1,
        pageSize: limit,
      ),
    );
    return board.copyWith(
      previewTracks: _toMusicInfos(result.songs).take(limit).toList(),
      coverUrl: board.coverUrl ?? signedCoverUrl(_client, result.coverPath),
    );
  }

  @override
  Future<PlaylistInfo> getLeaderboard({
    required MusicSource source,
    required String boardId,
    int? maxTracks,
  }) async {
    final result = await _guard(
      () => _client.toplistDetail(
        source: gatewaySourceCode(source),
        id: boardId,
        page: 1,
        pageSize: _pageSize(maxTracks),
      ),
    );
    return PlaylistInfo(
      id: boardId,
      name: result.name.isNotEmpty ? result.name : '${source.label}榜单',
      source: source,
      tracks: _toMusicInfos(result.songs),
      coverUrl: signedCoverUrl(_client, result.coverPath),
      trackCount: result.total,
    );
  }

  @override
  Future<PlaylistInfo> getAlbum({
    required MusicSource source,
    required String albumId,
    int? maxTracks,
  }) async {
    final result = await _guard(
      () => _client.albumDetail(
        source: gatewaySourceCode(source),
        id: albumId,
        page: 1,
        pageSize: _pageSize(maxTracks),
      ),
    );
    return PlaylistInfo(
      id: albumId,
      name: result.name.isNotEmpty ? result.name : '${source.label}专辑',
      source: source,
      tracks: _toMusicInfos(result.songs),
      coverUrl: signedCoverUrl(_client, result.coverPath),
      trackCount: result.total,
    );
  }

  @override
  Future<LyricInfo> getLyric({required MusicInfo musicInfo}) async {
    final lrc = await _guard(
      () => _client.lyric(
        source: gatewaySourceCode(musicInfo.source),
        id: musicInfo.id,
        name: musicInfo.name,
        artist: musicInfo.singer,
        album: musicInfo.meta.albumName,
        duration: _durationSeconds(musicInfo.interval),
        extra: _extra(musicInfo),
      ),
    );
    return LyricInfo(lyric: lrc ?? '');
  }

  @override
  Future<String?> getPicUrl({
    required MusicInfo musicInfo,
    bool preferCached = true,
  }) async {
    final cached = musicInfo.meta.picUrl?.trim();
    if (preferCached && cached != null && cached.isNotEmpty) return cached;

    final coverPath = musicInfo.raw['coverPath'];
    if (coverPath is String && coverPath.trim().isNotEmpty) {
      final signed = signedCoverUrl(_client, coverPath);
      if (signed != null) return signed;
    }
    return cached?.isEmpty == false ? cached : null;
  }

  /// 本次搜索实际要问哪些平台。
  ///
  /// `all` 按用户配置的顺序展开；单平台必须处于启用列表里，否则返回空，
  /// 避免用户已经关掉某个源却还能搜到它的歌。
  List<MusicSource> _searchTargets(MusicSource source) {
    final enabled = _enabledSearchSources.where((s) => s.isPlatform).toSet();
    if (source == MusicSource.all) {
      return [
        for (final item in _searchSourceOrder)
          if (enabled.contains(item)) item,
      ];
    }
    if (!source.isPlatform || !enabled.contains(source)) {
      return const <MusicSource>[];
    }
    return [source];
  }

  List<MusicInfo> _toMusicInfos(List<GatewayTrack> tracks) {
    final list = <MusicInfo>[];
    final seen = <String>{};
    for (final track in tracks) {
      final info = gatewayTrackToMusicInfo(
        track,
        artworkUrl: signedCoverUrl(_client, track.coverPath),
      );
      if (info == null) continue;
      // 同一平台同一 id 只留一条：上游分页偶尔会跨页重复。
      if (!seen.add('${info.source.code}:${info.id}')) continue;
      list.add(info);
    }
    return list;
  }

  /// 把网关错误翻成人话。界面统一展示 `e.toString()`，
  /// 不处理的话用户会看到 `GatewayException(...)`。
  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on GatewayException catch (error) {
      throw MusicBackendException(error.displayMessage);
    }
  }

  /// 详情一次取多少首。50 是列表页默认，最多 500（上游上限）。
  int _pageSize(int? maxTracks) {
    if (maxTracks == null || maxTracks <= 0) return 100;
    return maxTracks > 500 ? 500 : maxTracks;
  }

  Map<String, dynamic>? _extra(MusicInfo music) {
    final raw = music.raw['extra'];
    if (raw is Map<String, dynamic> && raw.isNotEmpty) return raw;
    if (raw is Map && raw.isNotEmpty) return Map<String, dynamic>.from(raw);
    return null;
  }

  int? _durationSeconds(String? interval) {
    if (interval == null || interval.isEmpty) return null;
    final parts = interval.split(':');
    if (parts.length != 2) return null;
    final minutes = int.tryParse(parts[0]);
    final seconds = int.tryParse(parts[1]);
    if (minutes == null || seconds == null) return null;
    return minutes * 60 + seconds;
  }
}
