import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/dio_factory.dart';
import '../../core/api/music_api.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/models/enums.dart';
import '../../core/models/search_category.dart';
import '../../core/models/search_response.dart';
import '../../core/services/app_logger.dart';
import '../../core/storage/settings_store.dart';
import '../discovery/discovery_controller.dart';

class SearchQuery {
  const SearchQuery({
    required this.keyword,
    required this.source,
    required this.page,
    this.category = SearchCategory.song,
  });

  final String keyword;
  final MusicSource source;
  final int page;
  final SearchCategory category;

  SearchQuery copyWith({
    String? keyword,
    MusicSource? source,
    int? page,
    SearchCategory? category,
  }) => SearchQuery(
    keyword: keyword ?? this.keyword,
    source: source ?? this.source,
    page: page ?? this.page,
    category: category ?? this.category,
  );

  @override
  bool operator ==(Object other) =>
      other is SearchQuery &&
      other.keyword == keyword &&
      other.source == source &&
      other.page == page &&
      other.category == category;

  @override
  int get hashCode => Object.hash(keyword, source, page, category);
}

class SearchState {
  const SearchState({
    this.keyword = '',
    this.source = MusicSource.all,
    this.page = 1,
    this.loading = false,
    this.loadingMore = false,
    this.error,
    this.response,
    this.collections,
    this.category = SearchCategory.song,
    this.searchActive = false,
  });

  final String keyword;
  final MusicSource source;
  final int page;
  final bool loading;

  /// 翻页加载中：与首次搜索区分开，避免把已有结果替换成加载态。
  final bool loadingMore;
  final String? error;
  final SearchResponse? response;

  /// 专辑 / 歌单分类的结果；单曲分类下为 null。
  final GatewayCollectionPage? collections;

  final SearchCategory category;
  final bool searchActive;

  bool get isSearchActive =>
      searchActive || loading || response != null || keyword.trim().isNotEmpty;

  SearchState copyWith({
    String? keyword,
    MusicSource? source,
    int? page,
    bool? loading,
    bool? loadingMore,
    Object? error = _sentinel,
    Object? response = _sentinel,
    Object? collections = _sentinel,
    SearchCategory? category,
    bool? searchActive,
  }) => SearchState(
    keyword: keyword ?? this.keyword,
    source: source ?? this.source,
    page: page ?? this.page,
    loading: loading ?? this.loading,
    loadingMore: loadingMore ?? this.loadingMore,
    error: identical(error, _sentinel) ? this.error : error as String?,
    response: identical(response, _sentinel)
        ? this.response
        : response as SearchResponse?,
    collections: identical(collections, _sentinel)
        ? this.collections
        : collections as GatewayCollectionPage?,
    category: category ?? this.category,
    searchActive: searchActive ?? this.searchActive,
  );

  static const _sentinel = Object();
}

class SearchController extends Notifier<SearchState> {
  Object? _activeRequest;
  final Map<SearchQuery, SearchResponse> _responseCache =
      <SearchQuery, SearchResponse>{};
  final Map<SearchQuery, Future<SearchResponse>> _inFlight =
      <SearchQuery, Future<SearchResponse>>{};

  /// 专辑 / 歌单的结果单独缓存：从「单曲」切过去再切回来不该重发请求。
  final Map<SearchQuery, GatewayCollectionPage> _collectionCache =
      <SearchQuery, GatewayCollectionPage>{};
  final Map<SearchQuery, Future<GatewayCollectionPage>> _collectionInFlight =
      <SearchQuery, Future<GatewayCollectionPage>>{};

  @override
  SearchState build() {
    ref.onDispose(() {
      _activeRequest = null;
      _responseCache.clear();
      _inFlight.clear();
      _collectionCache.clear();
      _collectionInFlight.clear();
    });
    ref.listen<Set<MusicSource>>(
      settingsProvider.select((settings) => settings.enabledSearchSources),
      (previous, next) {
        _activeRequest = Object();
        _responseCache.removeWhere(
          (query, _) =>
              query.source == MusicSource.all ||
              (query.source != MusicSource.all && !next.contains(query.source)),
        );
        _collectionCache.removeWhere(
          (query, _) =>
              query.source == MusicSource.all ||
              (query.source != MusicSource.all && !next.contains(query.source)),
        );
        final activeSource = state.isSearchActive
            ? _sourceEnabled(state.source, next)
                  ? state.source
                  : _defaultSearchSource(next)
            : _defaultSearchSource(next);
        final keyword = state.keyword;
        state = state.copyWith(
          source: activeSource,
          page: 1,
          loading: false,
          error: null,
          response: null,
          collections: null,
        );
        if (keyword.trim().isNotEmpty) {
          unawaited(search(keyword: keyword, source: activeSource));
        }
      },
    );
    ref.listen<MusicSource>(selectedDiscoverySourceProvider, (previous, next) {
      if (state.isSearchActive) return;
      final source = _defaultSearchSource();
      if (state.source == source) return;
      state = state.copyWith(source: source);
    });
    ref.listen<List<MusicSource>>(
      settingsProvider.select((settings) => settings.discoverySourceOrder),
      (previous, next) {
        _activeRequest = Object();
        _responseCache.removeWhere(
          (query, _) => query.source == MusicSource.all,
        );
        _collectionCache.removeWhere(
          (query, _) => query.source == MusicSource.all,
        );
        if (state.isSearchActive &&
            state.source == MusicSource.all &&
            state.keyword.trim().isNotEmpty) {
          unawaited(search(keyword: state.keyword, source: MusicSource.all));
        }
      },
    );
    return SearchState(source: _defaultSearchSource());
  }

  void setSource(MusicSource source) {
    final enabled = ref.read(settingsProvider).enabledSearchSources;
    if (source != MusicSource.all && !enabled.contains(source)) return;
    if (source == state.source) return;
    state = state.copyWith(source: source);
    if (state.keyword.trim().isNotEmpty) {
      search(keyword: state.keyword, source: source, page: 1);
    }
  }

  /// 切换搜索分类。
  ///
  /// 切过去**才**发请求：单曲快、专辑/歌单慢，三类一起并发会把最慢的
  /// 那一类拖成整个搜索的等待时间。已搜过的分类直接命中缓存，瞬间显示。
  void setCategory(SearchCategory category) {
    if (category == state.category) return;
    state = state.copyWith(category: category, page: 1, error: null);
    if (state.keyword.trim().isEmpty) return;
    unawaited(search(keyword: state.keyword, source: state.source, page: 1));
  }

  Future<void> search({
    required String keyword,
    MusicSource? source,
    int page = 1,
  }) async {
    final cleaned = keyword.trim();
    if (cleaned.isEmpty) {
      state = state.copyWith(error: '请输入歌名、歌手或专辑');
      return;
    }

    final activeSource = source ?? state.source;
    final query = SearchQuery(
      keyword: cleaned,
      source: activeSource,
      page: page,
      category: state.category,
    );

    // Identity-only marker: the underlying SDK fan-out doesn't accept a
    // CancelToken, so we just stamp each call with a fresh Object() and
    // discard the result if a newer call has started since.
    final request = Object();
    _activeRequest = request;

    state = state.copyWith(
      keyword: cleaned,
      source: activeSource,
      page: page,
      loading: false,
      loadingMore: false,
      error: null,
      searchActive: true,
    );

    if (query.category.isCollection) {
      await _searchCollections(query: query, request: request);
      return;
    }
    await _searchSongs(query: query, request: request);
  }

  Future<void> _searchSongs({
    required SearchQuery query,
    required Object request,
  }) async {
    final cleaned = query.keyword;
    final activeSource = query.source;
    final page = query.page;
    final cached = _responseCache[query];
    if (cached != null) {
      state = state.copyWith(response: cached);
      return;
    }

    state = state.copyWith(loading: true);
    final existing = _inFlight[query];
    final future =
        existing ??
        Future<SearchResponse>.sync(
          () => ref
              .read(musicApiProvider)
              .searchMusic(keyword: cleaned, source: activeSource, page: page),
        );
    if (existing == null) {
      _inFlight[query] = future;
    }
    unawaited(
      AppLogger.write(
        'search',
        '${existing == null ? 'START' : 'JOIN'} keyword="$cleaned" '
            'source=${activeSource.code} page=$page '
            'adapter=${currentNetworkAdapterLabel()}',
      ),
    );
    try {
      final result = await future;
      _responseCache[query] = result;
      if (!identical(request, _activeRequest)) return;
      unawaited(
        AppLogger.write(
          'search',
          'OK keyword="$cleaned" source=${activeSource.code} '
              'page=$page count=${result.list.length}',
        ),
      );
      state = state.copyWith(loading: false, response: result, error: null);
    } on DioException catch (e) {
      if (!identical(request, _activeRequest)) return;
      unawaited(
        AppLogger.write(
          'search',
          'FAIL keyword="$cleaned" source=${activeSource.code} '
              'page=$page error=$e',
        ),
      );
      state = state.copyWith(loading: false, error: describeDioError(e));
    } catch (e) {
      if (!identical(request, _activeRequest)) return;
      unawaited(
        AppLogger.write(
          'search',
          'FAIL keyword="$cleaned" source=${activeSource.code} '
              'page=$page error=$e',
        ),
      );
      state = state.copyWith(loading: false, error: e.toString());
    } finally {
      if (existing == null && identical(_inFlight[query], future)) {
        _inFlight.remove(query);
      }
    }
  }

  /// 专辑 / 歌单：只有网关能搜，失败要让用户看见原因（多半是没配网关）。
  Future<void> _searchCollections({
    required SearchQuery query,
    required Object request,
  }) async {
    final cached = _collectionCache[query];
    if (cached != null) {
      state = state.copyWith(collections: cached, error: null);
      return;
    }

    state = state.copyWith(loading: true);
    final existing = _collectionInFlight[query];
    final future =
        existing ??
        Future<GatewayCollectionPage>.sync(
          () => ref
              .read(musicApiProvider)
              .searchCollections(
                keyword: query.keyword,
                source: query.source,
                category: query.category,
                page: query.page,
              ),
        );
    if (existing == null) {
      _collectionInFlight[query] = future;
    }
    unawaited(
      AppLogger.write(
        'search',
        '${existing == null ? 'START' : 'JOIN'} type=${query.category.code} '
            'keyword="${query.keyword}" source=${query.source.code} '
            'page=${query.page}',
      ),
    );
    try {
      final result = await future;
      _collectionCache[query] = result;
      if (!identical(request, _activeRequest)) return;
      unawaited(
        AppLogger.write(
          'search',
          'OK type=${query.category.code} keyword="${query.keyword}" '
              'page=${query.page} count=${result.items.length}',
        ),
      );
      state = state.copyWith(loading: false, collections: result, error: null);
    } catch (e) {
      if (!identical(request, _activeRequest)) return;
      unawaited(
        AppLogger.write(
          'search',
          'FAIL type=${query.category.code} keyword="${query.keyword}" '
              'page=${query.page} error=$e',
        ),
      );
      state = state.copyWith(loading: false, error: e.toString());
    } finally {
      if (existing == null && identical(_collectionInFlight[query], future)) {
        _collectionInFlight.remove(query);
      }
    }
  }

  /// 专辑/歌单结果翻页：把下一页追加到已有结果后面。
  ///
  /// 搜索默认只取第一页，不翻页的话用户会觉得「结果不全」。
  /// 走独立方法而不是 search()，避免清空 keyword 缓存和重置列表。
  Future<void> loadMoreCollections() async {
    final current = state.collections;
    if (current == null || state.loading || state.loadingMore) return;
    final nextPage = state.page + 1;
    if (nextPage > current.totalPages) return;

    final query = SearchQuery(
      keyword: state.keyword.trim(),
      source: state.source,
      page: nextPage,
      category: state.category,
    );
    final cached = _collectionCache[query];
    if (cached != null) {
      state = state.copyWith(
        page: nextPage,
        collections: _mergeCollections(current, cached),
      );
      return;
    }

    final request = Object();
    _activeRequest = request;
    state = state.copyWith(loadingMore: true, error: null);
    try {
      final result = await ref
          .read(musicApiProvider)
          .searchCollections(
            keyword: query.keyword,
            source: query.source,
            category: query.category,
            page: query.page,
          );
      if (!identical(request, _activeRequest)) return;
      _collectionCache[query] = result;
      state = state.copyWith(
        page: nextPage,
        collections: _mergeCollections(current, result),
        loadingMore: false,
      );
    } catch (e) {
      if (!identical(request, _activeRequest)) return;
      state = state.copyWith(loadingMore: false, error: e.toString());
    }
  }

  /// 按 id+来源去重追加，避免上游分页重叠时卡片重复。
  GatewayCollectionPage _mergeCollections(
    GatewayCollectionPage current,
    GatewayCollectionPage next,
  ) {
    final seen = <String>{
      for (final item in current.items) '${item.source}:${item.id}',
    };
    final merged = <GatewayCollection>[...current.items];
    for (final item in next.items) {
      if (seen.add('${item.source}:${item.id}')) merged.add(item);
    }
    return GatewayCollectionPage(
      items: merged,
      total: next.total > 0 ? next.total : current.total,
      page: next.page,
      pageSize: next.pageSize,
      totalPages: next.totalPages,
    );
  }

  void clearError() {
    if (state.error != null) state = state.copyWith(error: null);
  }

  void resetToDiscovery() {
    _activeRequest = Object();
    state = SearchState(source: _defaultSearchSource());
  }

  bool _sourceEnabled(MusicSource source, Set<MusicSource> enabled) =>
      source == MusicSource.all || enabled.contains(source);

  MusicSource _defaultSearchSource([Set<MusicSource>? enabledSources]) {
    final enabled =
        enabledSources ?? ref.read(settingsProvider).enabledSearchSources;
    final discoverySource = ref.read(selectedDiscoverySourceProvider);
    return enabled.contains(discoverySource)
        ? discoverySource
        : MusicSource.all;
  }
}

final searchControllerProvider =
    NotifierProvider<SearchController, SearchState>(SearchController.new);
