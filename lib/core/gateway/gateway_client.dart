import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/dio_factory.dart';
import '../storage/settings_store.dart';
import 'gateway_config.dart';
import 'gateway_identity.dart';
import 'gateway_models.dart';
import 'track_probe.dart';

/// 网关错误分类。
///
/// 分成这几种而不是只抛一段文本，是因为界面要给出不同的下一步：
/// 令牌错要引导去设置页，网关版本旧要提示升级镜像，连不上要检查地址。
enum GatewayErrorKind {
  /// 还没填地址或令牌。
  notConfigured,

  /// 401：令牌不对。
  unauthorized,

  /// 403：已登录，但这个接口只限主人（例如用户管理）。
  forbidden,

  /// 403：当前身份缺少某项能力，`requiredCapability` 说明缺的是哪项。
  forbiddenCapability,

  /// 404：网关版本过旧（接口不存在），或地址指到了别的服务。
  notFound,

  /// 网关活着但上游 music-dl 不可用或登录态失效。
  upstreamUnavailable,

  /// 连不上：DNS、超时、隧道断开、证书问题。
  network,

  /// 网关返回了无法解析的内容。
  invalidResponse,

  /// 其他服务端错误。
  server,
}

class GatewayException implements Exception {
  const GatewayException(
    this.kind,
    this.message, {
    this.statusCode,
    this.requestId,
    this.code,
    this.requiredCapability,
  });

  final GatewayErrorKind kind;
  final String message;
  final int? statusCode;

  /// 网关为每个请求生成的 id，排查时拿它去 NAS 日志里搜最快。
  final String? requestId;

  /// 网关错误体里的 `code`（如 `forbidden_capability`），老网关可能没有。
  final String? code;

  /// `forbidden_capability` 时缺的那项能力名（如 `library-write`）。
  final String? requiredCapability;

  /// 直接展示给用户的一句话，必要时带排查提示。
  String get displayMessage {
    final suffix = requestId == null ? '' : '（请求号 $requestId）';
    return '$message$suffix';
  }

  @override
  String toString() => 'GatewayException($kind): $message';
}

class GatewayClient {
  GatewayClient(
    this.config, {
    NetworkAdapterMode adapterMode = NetworkAdapterMode.system,
    this.onUnauthorized,
    this.onCapabilityDenied,
  }) : _dio = _buildDio(config, adapterMode);

  final GatewayConfig config;
  final Dio _dio;

  /// 401 时的回调：用来清掉身份缓存，界面下次按未认出处理。
  final void Function()? onUnauthorized;

  /// 403 `forbidden_capability` 时的回调：用来刷新 `/api/me` 缓存，
  /// 让界面把已失效的入口收掉。
  final void Function()? onCapabilityDenied;

  String get baseUrl => config.baseUrl;

  /// 把网关返回的相对封面路径拼成可请求的绝对地址。
  ///
  /// 以前列表页用它直接喂给 `GatewayCover`，结果是**所有封面 401**：
  /// 拼出来是绝对地址，而 `GatewayCover` 为了不把令牌泄露给第三方图床，
  /// 对绝对地址一律不发 `Authorization`；`/api/cover` 又没有签名参数。
  ///
  /// 现在统一走 `signedCoverUrl()`（`core/gateway/gateway_cover.dart`）：
  /// 它会把 `tk` 签名拼进地址，不带请求头也能取图，播放页和系统锁屏卡片
  /// 同样能用。这个未签名的方法已删除，别再手写 `'$baseUrl$path'`。
  Map<String, String> get imageHeaders => {
    'Authorization': 'Bearer ${config.token}',
  };

  Future<GatewayHealth> health() async {
    final json = await _getJson('/healthz');
    return GatewayHealth.fromJson(json);
  }

  /// 当前令牌的身份与可用能力（`/api/me`）。
  ///
  /// 老网关没有这个接口会抛 [GatewayErrorKind.notFound]，调用方按主人
  /// 全部能力处理。不返回令牌本身。
  Future<GatewayIdentity> me() async {
    final json = await _getJson('/api/me');
    return GatewayIdentity.fromJson(json);
  }

  Future<NasTrackPage> libraryTracks({
    int offset = 0,
    int limit = 100,
    String? query,
    String? sort,
  }) async {
    final params = <String, dynamic>{'offset': offset, 'limit': limit};
    final keyword = query?.trim();
    if (keyword != null && keyword.isNotEmpty) params['q'] = keyword;
    if (sort != null && sort.isNotEmpty) params['sort'] = sort;

    final json = await _getJson('/api/library/tracks', query: params);
    return NasTrackPage.fromJson(json);
  }

  Future<NasPlayInfo> playUrl(String trackId) async {
    final json = await _getJson(
      '/api/play/local/${Uri.encodeComponent(trackId)}',
    );
    return NasPlayInfo.fromJson(json);
  }

  // ---- A 探索接口 ----

  /// 搜索。sources 是 music-dl 平台代码（netease/qq/kugou/kuwo/migu）。
  ///
  /// 搜索（带完整分页）。数据层用它，页面用它下面的 [search]。
  ///
  /// `sources` 是 music-dl 平台代码（netease/qq/kugou/kuwo/migu）；
  /// 传空表示交给上游按默认范围并发。
  Future<GatewayTrackPage> searchPage({
    required String query,
    String type = 'song',
    List<String> sources = const [],
    int page = 1,
    int? pageSize,
  }) async {
    final json = await _searchJson(
      query: query,
      type: type,
      sources: sources,
      page: page,
      pageSize: pageSize,
    );
    return GatewayTrackPage.fromJson(json);
  }

  /// 搜索专辑 / 歌单。`type` 只能传 `album` 或 `playlist`。
  ///
  /// 上游这两类页面比单曲重，网关给的是 60 秒超时；界面切到这两个分类
  /// 才发请求，不要和单曲搜索一起并发——实测会把单曲结果也拖慢。
  Future<GatewayCollectionPage> searchCollections({
    required String query,
    required String type,
    List<String> sources = const [],
    int page = 1,
    int? pageSize,
  }) async {
    final json = await _searchJson(
      query: query,
      type: type,
      sources: sources,
      page: page,
      pageSize: pageSize,
    );
    return GatewayCollectionPage.fromJson(json);
  }

  Future<Map<String, dynamic>> _searchJson({
    required String query,
    required String type,
    required List<String> sources,
    required int page,
    int? pageSize,
  }) async {
    final params = <String, dynamic>{'q': query, 'type': type, 'page': page};
    if (pageSize != null && pageSize > 0) params['page_size'] = pageSize;
    for (final s in sources) {
      params.update('sources', (v) => '$v,$s', ifAbsent: () => s);
    }
    return _getJson('/api/search', query: params);
  }

  /// 页面用的老形状：曲目 + 歌单卡片一起返回。
  ///
  /// `type` 只能是单值：网关一次只解析一种页面（单曲或歌单），
  /// 想要两类结果就得发两次请求，由界面决定要不要。
  Future<
    ({
      List<GatewayTrack> songs,
      List<GatewayCollection> collections,
      int total,
      bool hasMore,
    })
  >
  search({
    required String query,
    String type = 'song',
    List<String> sources = const [],
    int page = 1,
  }) async {
    final json = await _searchJson(
      query: query,
      type: type,
      sources: sources,
      page: page,
    );
    return (
      songs: _tracksFromJson(json),
      collections: _collectionsFromJson(json['collections']),
      total: (json['total'] as num?)?.toInt() ?? 0,
      hasMore: json['hasMore'] == true,
    );
  }

  /// 歌单详情（含分页与可选的头部信息）。
  Future<GatewayTrackPage> playlistDetail({
    required String source,
    required String id,
    String? name,
    int page = 1,
    int? pageSize,
  }) async {
    final params = <String, dynamic>{'page': page};
    if (name != null && name.trim().isNotEmpty) params['name'] = name.trim();
    if (pageSize != null && pageSize > 0) params['page_size'] = pageSize;
    final json = await _getJson(
      '/api/playlists/${Uri.encodeComponent(source)}/${Uri.encodeComponent(id)}',
      query: params,
    );
    return GatewayTrackPage.fromJson(json);
  }

  /// 榜单详情。
  Future<GatewayTrackPage> toplistDetail({
    required String source,
    required String id,
    String? name,
    int page = 1,
    int? pageSize,
  }) async {
    final params = <String, dynamic>{'page': page};
    if (name != null && name.trim().isNotEmpty) params['name'] = name.trim();
    if (pageSize != null && pageSize > 0) params['page_size'] = pageSize;
    final json = await _getJson(
      '/api/toplists/${Uri.encodeComponent(source)}/${Uri.encodeComponent(id)}',
      query: params,
    );
    return GatewayTrackPage.fromJson(json);
  }

  /// 专辑详情（上游较慢，网关给到 90 秒）。
  ///
  /// 必须用慢请求：music-dl 解析专辑页实测要 40 秒以上，默认 20 秒会先断，
  /// 用户看到的是「超时」，而网关其实还在等。
  Future<GatewayTrackPage> albumDetail({
    required String source,
    required String id,
    String? name,
    int page = 1,
    int? pageSize,
  }) async {
    final params = <String, dynamic>{'page': page};
    if (name != null && name.trim().isNotEmpty) params['name'] = name.trim();
    if (pageSize != null && pageSize > 0) params['page_size'] = pageSize;
    final json = await _getJsonSlow(
      '/api/albums/${Uri.encodeComponent(source)}/${Uri.encodeComponent(id)}',
      query: params,
      // 比网关自己的 90 秒再宽一点：宁可多等，也不要在网关快返回时先断开。
      receiveTimeout: const Duration(seconds: 120),
    );
    return GatewayTrackPage.fromJson(json);
  }

  /// 歌单/榜单详情的曲目（支持分页）。
  Future<({List<GatewayTrack> songs, int total, int totalPages})>
  playlistTracks({
    required String source,
    required String id,
    int page = 1,
  }) async {
    final result = await playlistDetail(source: source, id: id, page: page);
    return (
      songs: result.songs,
      total: result.total,
      totalPages: result.totalPages,
    );
  }

  Future<({List<GatewayTrack> songs, int total, int totalPages})>
  toplistTracks({
    required String source,
    required String id,
    int page = 1,
  }) async {
    final result = await toplistDetail(source: source, id: id, page: page);
    return (
      songs: result.songs,
      total: result.total,
      totalPages: result.totalPages,
    );
  }

  Future<List<GatewayToplistGroup>> toplists() async {
    final json = await _getJson('/api/toplists');
    final raw = json['groups'];
    final out = <GatewayToplistGroup>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map<String, dynamic>) {
          out.add(GatewayToplistGroup.fromJson(item));
        } else if (item is Map) {
          out.add(
            GatewayToplistGroup.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    return out;
  }

  Future<List<GatewayCollection>> recommend() async =>
      _collections('/api/recommend');

  /// 平台账号里的个人歌单（A5）。
  ///
  /// `sources` 是 music-dl 平台代码（netease/qq/kugou/soda/spotify）；上游只支持
  /// 这几个平台，传不支持的值会被当成「全部支持平台」返回，调用方要按需要的平台过滤。
  Future<List<GatewayCollection>> userPlaylists({
    List<String> sources = const [],
  }) async {
    final params = <String, dynamic>{};
    for (final s in sources) {
      params.update('sources', (v) => '$v,$s', ifAbsent: () => s);
    }
    final json = await _getJson('/api/user-playlists', query: params);
    return _collectionsFromJson(json['collections']);
  }

  Future<List<GatewayCollection>> _collections(String path) async {
    final json = await _getJson(path);
    return _collectionsFromJson(json['collections']);
  }

  /// 歌单分类（A6）。上游页面结构与歌单卡片一致，网关按 `categories` 返回。
  Future<List<GatewayCollection>> playlistCategories({
    List<String> sources = const [],
  }) async {
    final params = <String, dynamic>{};
    for (final s in sources) {
      params.update('sources', (v) => '$v,$s', ifAbsent: () => s);
    }
    final json = await _getJson('/api/playlist-categories', query: params);
    return _collectionsFromJson(json['categories']);
  }

  /// 某个分类下的歌单。
  Future<List<GatewayCollection>> categoryPlaylists({
    required String source,
    required String categoryId,
    String? categoryName,
    int page = 1,
  }) async {
    final params = <String, dynamic>{
      'source': source,
      'categoryId': categoryId,
      'page': page,
    };
    if (categoryName != null && categoryName.trim().isNotEmpty) {
      params['categoryName'] = categoryName.trim();
    }
    final json = await _getJson('/api/category-playlists', query: params);
    return _collectionsFromJson(json['collections']);
  }

  // ---- B 播放 / 歌词 ----

  /// 任意平台的播放地址。这是 App 摆脱 JS 音源的关键入口。
  Future<GatewayPlayInfo> playAny({
    required String source,
    required String id,
    String? name,
    String? artist,
    String? album,
    int? duration,
    Map<String, dynamic>? extra,
    bool autoSave = false,
  }) async {
    final params = <String, dynamic>{};
    if (autoSave) params['autoSave'] = 1;
    if (name != null) params['name'] = name;
    if (artist != null) params['artist'] = artist;
    if (album != null) params['album'] = album;
    if (duration != null && duration > 0) params['duration'] = duration;
    if (extra != null && extra.isNotEmpty) {
      params['extra'] = Uri.encodeComponent(_jsonEncode(extra));
    }
    final json = await _getJson(
      '/api/play/${Uri.encodeComponent(source)}/${Uri.encodeComponent(id)}',
      query: params,
    );
    return GatewayPlayInfo.fromJson(json);
  }

  Future<String?> lyric({
    required String source,
    required String id,
    String? name,
    String? artist,
    String? album,
    int? duration,
    Map<String, dynamic>? extra,
  }) async {
    final params = <String, dynamic>{};
    if (name != null) params['name'] = name;
    if (artist != null) params['artist'] = artist;
    if (album != null && album.isNotEmpty) params['album'] = album;
    if (duration != null && duration > 0) params['duration'] = duration;
    if (extra != null && extra.isNotEmpty) {
      params['extra'] = Uri.encodeComponent(_jsonEncode(extra));
    }
    final json = await _getJson(
      '/api/lyric/${Uri.encodeComponent(source)}/${Uri.encodeComponent(id)}',
      query: params,
    );
    return json['lrc'] as String?;
  }

  Future<void> reportPlayFailure(
    String source,
    String id,
    String reason,
  ) async {
    try {
      await _postJson(
        '/api/play-feedback',
        body: {'source': source, 'id': id, 'reason': reason},
      );
    } on GatewayException {
      // 上报失败不能影响播放流程。
    }
  }

  // ---- B2 批量可播性探测 ----

  /// 问网关「这批歌到底能不能播」。
  ///
  /// 网关侧会解析直链、必要时换源，结论会缓存（能播 12 小时、不能播 6 小时），
  /// 所以整页重开不会重新探一遍。单批上限 50 首，调用方自己分批。
  ///
  /// 返回的 key 与播放队列的 id 一致（`source:id:remote`，见 `remoteTrackKey`），
  /// 播放器可以直接拿它去跳过。
  Future<Map<String, TrackProbeResult>> probeTracks(
    List<GatewayTrack> tracks, {
    bool force = false,
  }) async {
    if (tracks.isEmpty) return const {};
    final json = await _postJson(
      '/api/tracks/probe',
      body: {
        'songs': [
          for (final t in tracks)
            {
              'source': t.source,
              'id': t.id,
              'name': t.title,
              'artist': t.artist,
              'album': t.album,
              'duration': t.duration,
              'extra': _jsonEncode(t.extra),
            },
        ],
        if (force) 'force': true,
      },
    );

    final raw = json['results'];
    if (raw is! Map) return const {};
    final out = <String, TrackProbeResult>{};
    raw.forEach((key, value) {
      if (key is! String || value is! Map) return;
      out[key] = TrackProbeResult.fromJson(Map<String, dynamic>.from(value));
    });
    return out;
  }

  // ---- C 存到 NAS ----

  Future<GatewayDownloadResult> saveToNas(List<GatewayTrack> songs) async {
    final json = await _postJson(
      '/api/downloads',
      body: {
        'songs': songs
            .map(
              (s) => {
                'id': s.id,
                'source': s.source,
                // 入队契约字段叫 name（不是 title）。上游按 name 生成文件名，
                // 传错字段名会让文件变成「Unknown - 歌手」，歌名丢掉。
                'name': s.title,
                'artist': s.artist,
                'album': s.album,
                'cover': s.coverPath ?? '',
                'extra': _jsonEncode(s.extra),
              },
            )
            .toList(),
      },
    );
    return GatewayDownloadResult.fromJson(json);
  }

  /// 整单入队（C3）。`kind` 只认 `playlist` / `toplist` / `album`。
  ///
  /// 网关在上游失败时会返回 4xx/5xx，这里如实抛出 [GatewayException]，
  /// 由调用方决定是否退回逐首提交 —— 客户端不做"猜着重试"。
  Future<GatewayContainerResult> saveContainer({
    required String kind,
    required String source,
    required String id,
  }) async {
    final json = await _postJson(
      '/api/downloads/container',
      body: {'kind': kind, 'source': source, 'id': id},
    );
    return GatewayContainerResult.fromJson(json);
  }

  Future<GatewayDownloadQueue> downloadQueue({
    String? status,
    int page = 1,
  }) async {
    final params = <String, dynamic>{'page': page};
    if (status != null && status.isNotEmpty) params['status'] = status;
    final json = await _getJson('/api/downloads', query: params);
    return GatewayDownloadQueue.fromJson(json);
  }

  Future<void> downloadAction(String id, String action) async {
    await _postJson('/api/downloads/${Uri.encodeComponent(id)}/$action');
  }

  /// 删除存歌队列里的一个任务（C5 的 DELETE 形态）。
  Future<void> deleteDownloadTask(String id) async {
    await _deleteJson(
      '/api/downloads/${Uri.encodeComponent(id)}',
      notFoundMessage: '服务器上找不到这个下载任务，可能已经被删掉了',
    );
  }

  /// 服务器下载记录（C6）：上游是持久化的下载历史，不是当前队列。
  Future<GatewayDownloadHistoryPage> downloadHistory({
    int page = 1,
    int pageSize = 30,
  }) async {
    final json = await _getJson(
      '/api/downloads/history',
      query: <String, dynamic>{'page': page, 'page_size': pageSize},
    );
    return GatewayDownloadHistoryPage.fromJson(json);
  }

  Future<void> refreshLibrary() async {
    await _postJson('/api/library/refresh');
  }

  /// 从 NAS 上删除一首歌（不可逆，调用方必须先二次确认）。
  ///
  /// 网关只接受曲库里已有的 id；文件路径与「是否在下载目录内」由 music-dl 校验，
  /// App 侧不传路径，也就没有路径穿越的空间。
  Future<void> deleteLibraryTrack(String trackId) async {
    await _deleteJson('/api/library/tracks/${Uri.encodeComponent(trackId)}');
  }

  // ---- D NAS 曲库聚合 / 集合 / 自检 ----

  /// music-dl 里的集合列表（导入过的整单）。
  Future<List<NasCollection>> libraryCollections() async {
    final json = await _getJson('/api/library/collections');
    final raw = json['collections'];
    final out = <NasCollection>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map<String, dynamic>) {
          out.add(NasCollection.fromJson(item));
        } else if (item is Map) {
          out.add(NasCollection.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return out;
  }

  /// 某个集合里的曲目。形状与 A 节的歌曲一致，同样支持在线平台音源。
  Future<List<GatewayTrack>> libraryCollectionSongs(String id) async {
    final json = await _getJson(
      '/api/library/collections/${Uri.encodeComponent(id)}/songs',
    );
    final raw = json['songs'];
    final out = <GatewayTrack>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map<String, dynamic>) {
          out.add(GatewayTrack.fromJson(item));
        } else if (item is Map) {
          out.add(GatewayTrack.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return out;
  }

  // ---- 歌单镜像到 music-dl ----
  //
  // 只写「手工歌单」：建单、改名、批量加歌、批量删歌。导入的外部歌单上游
  // 不允许编辑，网关也不会给它们发这些请求。

  Future<String> createLibraryCollection({
    required String name,
    String description = '',
  }) async {
    final json = await _postJson(
      '/api/library/collections',
      body: <String, dynamic>{'name': name, 'description': description},
    );
    final id = json['id']?.toString() ?? '';
    if (id.isEmpty) {
      throw const GatewayException(
        GatewayErrorKind.invalidResponse,
        '网关建歌单时没返回 id',
      );
    }
    return id;
  }

  Future<void> renameLibraryCollection(
    String id, {
    required String name,
  }) async {
    await _putJson(
      '/api/library/collections/${Uri.encodeComponent(id)}',
      body: <String, dynamic>{'name': name},
    );
  }

  /// 批量加歌。`songs` 里每首至少要有 id 和 source。
  /// 返回 added / duplicate / failed，方便界面说清「加了几首、跳过几首」。
  Future<Map<String, dynamic>> addLibraryCollectionSongs(
    String id,
    List<Map<String, dynamic>> songs,
  ) async {
    return _postJson(
      '/api/library/collections/${Uri.encodeComponent(id)}/songs',
      body: <String, dynamic>{'songs': songs},
    );
  }

  Future<void> removeLibraryCollectionSongs(
    String id,
    List<Map<String, dynamic>> songs,
  ) async {
    await _deleteJson(
      '/api/library/collections/${Uri.encodeComponent(id)}/songs',
      body: <String, dynamic>{'songs': songs},
      notFoundMessage: '服务器上的歌单不存在，可能已经被删掉了',
    );
  }

  /// 解析自检：网关会用当前解析规则跑一遍上游，失败即代表上游改版。
  ///
  /// 三个用例串行跑，最坏要一分钟（20s + 30s + 15s），所以单独放宽
  /// 接收超时；用默认 20 秒会让它稳定误报"超时"。
  Future<GatewaySelfCheck> selfcheck() async {
    final json = await _getJsonSlow(
      '/api/selfcheck',
      receiveTimeout: const Duration(seconds: 90),
    );
    return GatewaySelfCheck.fromJson(json);
  }

  // ---- App 备份（歌单） ----

  /// 读服务器上那份备份。没有做过备份时返回 `rev=0`、`data=null`。
  Future<AppStateRecord> readAppState(String name) async {
    final json = await _getJson('/api/app-state/${Uri.encodeComponent(name)}');
    return AppStateRecord.fromJson(json);
  }

  /// 写备份。`baseRev` 必须等于读到的 rev，否则抛 [AppStateConflict]，
  /// 由调用方合并后用 [AppStateConflict.current] 里的 rev 重写一次。
  Future<AppStateRecord> writeAppState(
    String name, {
    required int baseRev,
    required Object data,
  }) async {
    final Response<dynamic> response;
    final path = '/api/app-state/${Uri.encodeComponent(name)}';
    try {
      response = await _dio.put<dynamic>(
        path,
        data: <String, dynamic>{'baseRev': baseRev, 'data': data},
        options: Options(
          headers: {'Authorization': 'Bearer ${config.token}'},
          validateStatus: (_) => true,
        ),
      );
    } on DioException catch (error) {
      throw _mapDioError(error);
    }

    final status = response.statusCode ?? 0;
    final body = response.data;
    if (status == 401) {
      throw _unauthorized('令牌不正确，请到设置里重新填写网关令牌');
    }
    if (status == 409) {
      final current = _mapOrNull(body)?['current'];
      final map = current is Map ? Map<String, dynamic>.from(current) : null;
      throw AppStateConflict(
        map == null ? AppStateRecord.empty : AppStateRecord.fromJson(map),
      );
    }
    if (status == 503) {
      // 网关没挂数据卷：把「怎么补」说清楚，比一句“服务器错误”有用。
      final hint = _errorHint(body);
      throw GatewayException(
        GatewayErrorKind.server,
        hint == null || hint.isEmpty
            ? '服务器没有开启数据目录，暂时存不了备份'
            : '服务器没有开启数据目录：$hint',
        statusCode: 503,
      );
    }
    if (status < 200 || status >= 300) {
      throw _mapErrorBody(status, body);
    }
    final map = _mapOrNull(body);
    return map == null ? AppStateRecord.empty : AppStateRecord.fromJson(map);
  }

  String? _errorHint(Object? data) {
    final error = _mapOrNull(data)?['error'];
    if (error is! Map) return null;
    return (error['hint'] as String?)?.trim();
  }

  Map<String, dynamic>? _mapOrNull(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return null;
  }

  // ---- 内部工具 ----
  List<GatewayTrack> _tracksFromJson(Map<String, dynamic> json) {
    final songs = <GatewayTrack>[];
    final raw = json['songs'];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map<String, dynamic>) {
          songs.add(GatewayTrack.fromJson(item));
        } else if (item is Map) {
          songs.add(GatewayTrack.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return songs;
  }

  List<GatewayCollection> _collectionsFromJson(Object? raw) {
    final out = <GatewayCollection>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map<String, dynamic>) {
          out.add(GatewayCollection.fromJson(item));
        } else if (item is Map) {
          out.add(GatewayCollection.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return out;
  }

  String _jsonEncode(Map<String, dynamic> value) =>
      const JsonEncoder().convert(value);

  /// PUT 与 POST 的错误处理一致；404 同样是「网关镜像太旧」。
  Future<Map<String, dynamic>> _putJson(
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final Response<dynamic> response;
    try {
      response = await _dio.put<dynamic>(
        path,
        data: body,
        options: Options(
          headers: {'Authorization': 'Bearer ${config.token}'},
          validateStatus: (_) => true,
        ),
      );
    } on DioException catch (error) {
      throw _mapDioError(error);
    }
    final status = response.statusCode ?? 0;
    final data = response.data;
    if (status == 401) {
      throw _unauthorized('令牌不正确');
    }
    if (status == 404) {
      throw const GatewayException(
        GatewayErrorKind.notFound,
        '网关镜像版本过旧，请升级到支持歌单同步的版本',
        statusCode: 404,
      );
    }
    if (status < 200 || status >= 300) {
      throw _mapErrorBody(status, data);
    }
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    return <String, dynamic>{};
  }

  Future<Map<String, dynamic>> _postJson(
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final Response<dynamic> response;
    try {
      response = await _dio.post<dynamic>(
        path,
        data: body,
        options: Options(
          headers: {'Authorization': 'Bearer ${config.token}'},
          validateStatus: (_) => true,
        ),
      );
    } on DioException catch (error) {
      throw _mapDioError(error);
    }
    final status = response.statusCode ?? 0;
    final data = response.data;
    if (status == 401) {
      throw _unauthorized('令牌不正确');
    }
    if (status == 404) {
      throw const GatewayException(
        GatewayErrorKind.notFound,
        '网关镜像版本过旧，请升级到 0.3.0 以上',
        statusCode: 404,
      );
    }
    if (status < 200 || status >= 300) {
      throw _mapErrorBody(status, data);
    }
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    return <String, dynamic>{};
  }

  /// DELETE 的返回体是 `{deleted: true}`，没有业务数据；
  /// 单独写一份是为了把 404 解释成「这首歌没了」，而不是 [_postJson] 里那句
  /// 「镜像版本过旧」——删歌撞 404 时后者会把人带偏。
  Future<void> _deleteJson(
    String path, {
    Map<String, dynamic>? body,
    String notFoundMessage = '服务器上找不到这首歌，可能已经被删掉了',
  }) async {
    final Response<dynamic> response;
    try {
      response = await _dio.delete<dynamic>(
        path,
        data: body,
        options: Options(
          headers: {'Authorization': 'Bearer ${config.token}'},
          validateStatus: (_) => true,
        ),
      );
    } on DioException catch (error) {
      throw _mapDioError(error);
    }
    final status = response.statusCode ?? 0;
    if (status == 401) {
      throw _unauthorized('令牌不正确，请到设置里重新填写网关令牌');
    }
    if (status == 404) {
      throw GatewayException(
        GatewayErrorKind.notFound,
        notFoundMessage,
        statusCode: 404,
      );
    }
    if (status < 200 || status >= 300) {
      throw _mapErrorBody(status, response.data);
    }
  }

  /// 优先用自己配置的地址 + 相对路径，而不是网关推断的绝对地址。
  ///
  /// 网关靠反代的 `X-Forwarded-Proto` 判断协议；反代漏配时它会拼出
  /// `http://`，iOS 的 ATS 会直接拒绝。用用户亲手填的地址永远不会有这个问题。
  String streamUri(NasPlayInfo info) {
    if (info.path.isNotEmpty) return '$baseUrl${info.path}';
    return info.url;
  }

  Future<Map<String, dynamic>> _getJson(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    final Response<dynamic> response;
    try {
      response = await _dio.get<dynamic>(
        path,
        queryParameters: query,
        options: Options(
          headers: {'Authorization': 'Bearer ${config.token}'},
          // 自己判断状态码，才能读到错误体里的 code/message/requestId。
          validateStatus: (_) => true,
        ),
      );
    } on DioException catch (error) {
      throw _mapDioError(error);
    }

    final status = response.statusCode ?? 0;
    final data = response.data;

    if (status == 401) {
      throw _unauthorized('令牌不正确，请到设置里重新填写网关令牌');
    }
    if (status == 404) {
      throw const GatewayException(
        GatewayErrorKind.notFound,
        '网关没有这个接口，可能是镜像版本过旧',
        statusCode: 404,
      );
    }
    if (status < 200 || status >= 300) {
      throw _mapErrorBody(status, data);
    }

    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);

    throw const GatewayException(
      GatewayErrorKind.invalidResponse,
      '网关返回的数据格式不正确',
    );
  }

  /// 与 [_getJson] 相同，只是允许覆盖单次接收超时。
  ///
  /// 只给自检这类"网关要串行跑多个上游用例"的接口用；其余接口保持
  /// 默认超时，避免一个慢请求长时间占着界面。
  Future<Map<String, dynamic>> _getJsonSlow(
    String path, {
    required Duration receiveTimeout,
    Map<String, dynamic>? query,
  }) async {
    final Response<dynamic> response;
    try {
      response = await _dio.get<dynamic>(
        path,
        queryParameters: query,
        options: Options(
          headers: {'Authorization': 'Bearer ${config.token}'},
          validateStatus: (_) => true,
          receiveTimeout: receiveTimeout,
        ),
      );
    } on DioException catch (error) {
      throw _mapDioError(error);
    }

    final status = response.statusCode ?? 0;
    final data = response.data;

    if (status == 401) {
      throw _unauthorized('令牌不正确，请到设置里重新填写网关令牌');
    }
    if (status == 404) {
      throw const GatewayException(
        GatewayErrorKind.notFound,
        '网关没有这个接口，可能是镜像版本过旧',
        statusCode: 404,
      );
    }
    if (status < 200 || status >= 300) {
      throw _mapErrorBody(status, data);
    }
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);

    throw const GatewayException(
      GatewayErrorKind.invalidResponse,
      '网关返回的数据格式不正确',
    );
  }

  /// 令牌失效（401）：先通知外部清掉身份缓存，再抛出。
  GatewayException _unauthorized(String message) {
    onUnauthorized?.call();
    return GatewayException(
      GatewayErrorKind.unauthorized,
      message,
      statusCode: 401,
    );
  }

  GatewayException _mapErrorBody(int status, Object? data) {
    return mapGatewayErrorBody(
      status,
      data,
      onCapabilityDenied: onCapabilityDenied,
    );
  }

  /// 把网关的 JSON 错误体翻译成 [GatewayException]。
  ///
  /// 公开成静态方法是为了测试能直接喂错误体，不用起 HTTP 服务。
  static GatewayException mapGatewayErrorBody(
    int status,
    Object? data, {
    void Function()? onCapabilityDenied,
  }) {
    String? message;
    String? hint;
    String? requestId;
    String? code;
    String? requiredCapability;
    if (data is Map) {
      final error = data['error'];
      if (error is Map) {
        message = (error['message'] as String?)?.trim();
        hint = (error['hint'] as String?)?.trim();
        requestId = (error['requestId'] as String?)?.trim();
        code = (error['code'] as String?)?.trim();
        requiredCapability =
            (error['requiredCapability'] as String?)?.trim();
      }
    }
    if (code == 'forbidden_capability') {
      // 主人刚在管理页收掉了这项能力：通知外部重新拉一次 /api/me，
      // 界面据此把对应入口收掉，免得用户反复点一个永远失败的按钮。
      onCapabilityDenied?.call();
      final text = message == null || message.isEmpty
          ? '当前身份没有这项权限'
          : message;
      return GatewayException(
        GatewayErrorKind.forbiddenCapability,
        hint == null || hint.isEmpty ? text : '$text（$hint）',
        statusCode: status,
        requestId: requestId,
        code: code,
        requiredCapability: requiredCapability,
      );
    }
    if (code == 'forbidden') {
      final text = message == null || message.isEmpty
          ? '只有主人令牌可以执行这个操作'
          : message;
      return GatewayException(
        GatewayErrorKind.forbidden,
        hint == null || hint.isEmpty ? text : '$text（$hint）',
        statusCode: status,
        requestId: requestId,
        code: code,
      );
    }
    if (message == null || message.isEmpty) {
      message = '网关返回 $status';
    }
    return GatewayException(
      GatewayErrorKind.server,
      message,
      statusCode: status,
      requestId: requestId,
      code: code,
      requiredCapability: requiredCapability,
    );
  }

  GatewayException _mapDioError(DioException error) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return const GatewayException(
          GatewayErrorKind.network,
          '连接网关超时，检查网络或服务器是否在线',
        );
      case DioExceptionType.connectionError:
        return const GatewayException(
          GatewayErrorKind.network,
          '连不上网关，检查地址是否写对、隧道是否在线',
        );
      case DioExceptionType.badCertificate:
        return const GatewayException(GatewayErrorKind.network, '网关证书校验失败');
      case DioExceptionType.cancel:
        return const GatewayException(GatewayErrorKind.network, '请求已取消');
      // 其余（badResponse / transformTimeout / unknown）都归到网络层：
      // 不逐项列举是为了不被 dio 新增的枚举值卡住编译。
      default:
        final detail = _dioErrorDetail(error);
        return GatewayException(
          GatewayErrorKind.network,
          detail.isEmpty ? '网络请求失败' : '网络请求失败：$detail',
        );
    }
  }

  /// 取底层原因，别再只回一句「网络请求失败」。
  ///
  /// 原生适配器的失败（证书、连不上、被系统拦截）被 dio 包成 unknown，
  /// 真正的原因在 `error.error` 里，直接丢掉等于诊断时两眼一抹黑。
  String _dioErrorDetail(DioException error) {
    final raw = error.message ?? _describeUnderlying(error.error) ?? '';
    final text = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (text.isEmpty) return '';
    return text.length > 120 ? '${text.substring(0, 120)}…' : text;
  }

  String? _describeUnderlying(Object? value) {
    if (value == null) return null;
    if (value is DioException) return _describeUnderlying(value.error);
    final dynamic err = value;
    try {
      final message = err.message;
      if (message is String && message.trim().isNotEmpty) return message;
    } on Object {
      // 没有 message 字段的异常类型，退回 toString。
    }
    final text = value.toString();
    // Dart 异常常见的 `XxxException: ` 前缀对用户没意义。
    return text.replaceFirst(RegExp(r'^\w*Exception:?\s*'), '');
  }

  void close() => _dio.close(force: true);

  static Dio _buildDio(GatewayConfig config, NetworkAdapterMode adapterMode) {
    return createDio(
      BaseOptions(
        baseUrl: config.baseUrl,
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 20),
        // 列表首次请求要让网关去上游拉全库，1128 首约 1 秒，
        // 但冷启动上游慢时可能到数秒，给足余量。
        sendTimeout: const Duration(seconds: 10),
        responseType: ResponseType.json,
        headers: const {'Accept': 'application/json'},
      ),
      adapterMode: adapterMode,
    );
  }
}

/// 用任意一份配置探测连通性，供设置页"测试连接"使用。
///
/// 独立于 [gatewayClientProvider]，因为此时配置还没保存，
/// 甚至可能是错的 —— 探测失败不能让全局状态变脏。
Future<GatewayHealth> probeGateway(GatewayConfig config) async {
  final client = GatewayClient(config);
  try {
    return await client.health();
  } finally {
    client.close();
  }
}

final gatewayClientProvider = Provider<GatewayClient?>((ref) {
  final config = ref.watch(gatewayConfigProvider).valueOrNull;
  if (config == null || !config.isConfigured) return null;

  final adapterMode = ref.watch(
    settingsProvider.select((settings) => settings.networkAdapterMode),
  );
  // 权限被收回（403 forbidden_capability）或令牌被重置（401）时，
  // 身份缓存必须作废，否则界面会一直显示已经失效的入口。
  void invalidateIdentity() {
    try {
      ref.invalidate(gatewayIdentityProvider);
    } on StateError {
      // provider 已销毁（配置刚被清空）：没有缓存可清。
    }
  }

  final client = GatewayClient(
    config,
    adapterMode: adapterMode,
    onUnauthorized: invalidateIdentity,
    onCapabilityDenied: invalidateIdentity,
  );
  ref.onDispose(client.close);
  return client;
});
