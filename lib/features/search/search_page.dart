import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart' hide SearchController;
import 'package:flutter/material.dart' as material show SearchController;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/music_api.dart';
import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_cover.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/gateway/gateway_track_mapper.dart';
import '../../core/models/search_category.dart';
import '../shell/shell_bottom_area.dart';
import '../../core/debug/debug_paint_guard.dart';
import '../../core/gateway/nas_library_controller.dart';
import '../../core/models/enums.dart';
import '../../core/models/music_info.dart';
import '../../core/storage/settings_store.dart';
import '../../core/ui/app_toast.dart';
import '../../core/ui/expressive_loading_status.dart';
import '../downloads/download_progress.dart';
import '../downloads/track_download_target_sheet.dart';
import '../gateway/gateway_widgets.dart';
import '../discovery/discovery_content.dart';
import '../discovery/discovery_controller.dart';
import '../music_sources/music_source_action_guard.dart';
import '../player/player_controller.dart';
import '../playlists/playlist_browser_sheet.dart';
import '../playlists/playlist_models.dart';
import '../playlists/playlist_store.dart';
import '../shell/widgets/shell_header.dart';
import 'search_controller.dart';
import 'search_toolbar_state.dart';
import 'widgets/search_category_tabs.dart';
import 'widgets/search_result_tile.dart';
import 'widgets/source_filter_chips.dart';
import '../shell/shell_navigation.dart';

class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key});

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  late final material.SearchController _controller;
  late final FocusNode _searchFocus;
  late final ScrollController _resultsScrollController;
  Object? _tipRequest;
  Timer? _suggestionDebounce;
  List<String> _suggestions = const <String>[];
  String _suggestionQuery = '';
  bool _searchFocused = false;
  AppToastHandle? _searchErrorToast;

  @override
  void initState() {
    super.initState();
    _controller = material.SearchController();
    _searchFocus = FocusNode(debugLabel: 'discovery-search');
    _resultsScrollController = ScrollController();
    _controller.text = ref.read(searchControllerProvider).keyword;
    _searchFocus.addListener(_handleSearchFocusChanged);
    _controller.addListener(_handleQueryChanged);
  }

  @override
  void dispose() {
    _tipRequest = null;
    _suggestionDebounce?.cancel();
    _searchFocus.removeListener(_handleSearchFocusChanged);
    _searchFocus.dispose();
    _controller.removeListener(_handleQueryChanged);
    _dismissSearchErrorToast();
    _controller.dispose();
    _resultsScrollController.dispose();
    super.dispose();
  }

  /// 聚焦后不再弹模态搜索层：发现页留在原地，键盘只是把内容顶上去。
  void _handleSearchFocusChanged() {
    if (!mounted) return;
    final focused = _searchFocus.hasFocus;
    if (focused == _searchFocused) return;
    setState(() => _searchFocused = focused);
    if (!focused) return;
    final query = _controller.text.trim();
    if (query.isEmpty) return;
    _suggestionQuery = query;
    _suggestionDebounce?.cancel();
    unawaited(_fetchSuggestions(query));
  }

  void _handleQueryChanged() {
    if (!mounted) return;
    final query = _controller.text.trim();
    if (query == _suggestionQuery) return;
    _suggestionQuery = query;
    _suggestionDebounce?.cancel();
    _tipRequest = null;
    if (query.isEmpty) {
      if (_suggestions.isNotEmpty) {
        setState(() => _suggestions = const <String>[]);
      }
      return;
    }
    if (!_searchFocused) return;
    // 建议面板和清除按钮都跟着文本变，文本一改就要重建一次。
    setState(() {});
    _suggestionDebounce = Timer(
      const Duration(milliseconds: 220),
      () => unawaited(_fetchSuggestions(query)),
    );
  }

  /// 联想词只是锦上添花：拉不到就保持现有列表，不弹任何错误。
  Future<void> _fetchSuggestions(String query) async {
    // Identity-only marker — the SDK fan-out can't really cancel, so we just
    // ignore the result if a newer keystroke has started another tip lookup.
    final request = Object();
    _tipRequest = request;
    try {
      final api = ref.read(musicApiProvider);
      final tips = await api.searchTip(
        keyword: query,
        source: _sourceForSearchRequest(ref.read(searchControllerProvider)),
      );
      if (!mounted ||
          !identical(request, _tipRequest) ||
          query != _controller.text.trim()) {
        return;
      }
      final seen = <String>{};
      final items = tips
          .map((tip) => tip.trim())
          .where((tip) => tip.isNotEmpty && seen.add(tip))
          .take(8)
          .toList(growable: false);
      setState(() => _suggestions = items);
    } on DioException {
      // 网络抖动时保留上一批联想词，比闪成空白更好。
    }
  }

  Future<void> _runSearch({
    String? keyword,
    int page = 1,
    bool scrollToTopOnSuccess = false,
  }) async {
    DebugPaintGuard.disableNow();
    final query = (keyword ?? _controller.text).trim();
    if (query.isEmpty) {
      showAppToast(context, '请输入歌名、歌手或专辑', type: AppToastType.warning);
      return;
    }
    _controller.text = query;
    _controller.selection = TextSelection.collapsed(offset: query.length);
    _dismissTransientRoutes();
    _releaseSearchFocus();

    final requestedSource = _sourceForSearchRequest(
      ref.read(searchControllerProvider),
    );
    await ref
        .read(searchControllerProvider.notifier)
        .search(keyword: query, source: requestedSource, page: page);
    if (!scrollToTopOnSuccess || !mounted) return;

    final completedState = ref.read(searchControllerProvider);
    final response = completedState.response;
    final requestStillMatches =
        !completedState.loading &&
        completedState.error == null &&
        completedState.keyword == query &&
        completedState.source == requestedSource &&
        completedState.page == page &&
        response?.page == page;
    if (!requestStillMatches) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_resultsScrollController.hasClients) return;
      _resultsScrollController.jumpTo(
        _resultsScrollController.position.minScrollExtent,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(searchControllerProvider);

    ref.listen<Set<MusicSource>>(
      settingsProvider.select((settings) => settings.enabledSearchSources),
      (previous, next) {
        _tipRequest = null;
        _suggestions = const <String>[];
      },
    );

    ref.listen<SearchState>(
      searchControllerProvider,
      _handleSearchStateChanged,
    );

    final keyword = _controller.text.trim();
    // 输入态优先于结果态：正在改关键词时先给联想词，收起键盘再看结果。
    // 这里刻意不用模态搜索层——那样会盖住底部导航，看起来像卡死。
    final showingSuggestions = _searchFocused && keyword.isNotEmpty;

    _syncToolbarState(state, suggestionsVisible: showingSuggestions);

    return Scaffold(
      // 外层 AppShell 的 Scaffold 已经为键盘让过位，这里再缩一次会空出一大块。
      resizeToAvoidBottomInset: false,
      body: RepaintBoundary(
        child: Column(
          children: [
            // 首页自绘「发现」标题（AppShell 对发现区路由不占顶栏空间），
            // 打开歌单/榜单详情时导航器高度不变，容器变换才不会跳动。
            ShellSectionHeader(
              title: '发现',
              compact: true,
              fontSize: 22,
              // 歌单分类页此前只躲在「探索全网」里，用户根本找不到。
              // 放在常驻标题行右侧，切歌单分类或不搜索都一眼可见。
              trailing: const _BrowseShortcut(),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
              child: _NativeSearchField(
                controller: _controller,
                focusNode: _searchFocus,
                focused: _searchFocused,
                onSubmitted: (v) => _runSearch(keyword: v),
                loading: state.loading,
                onClear: _returnToDiscovery,
                onCancel: _returnToDiscovery,
              ),
            ),
            if (showingSuggestions)
              Expanded(
                child: _SearchSuggestionsPanel(
                  keyword: keyword,
                  suggestions: _suggestions,
                  onSubmit: (value) => _runSearch(keyword: value),
                  onComplete: _fillKeyword,
                ),
              )
            else if (state.isSearchActive) ...[
              const SearchCategoryTabs(),
              const SizedBox(height: 6),
              const SourceFilterChips(),
              const SizedBox(height: 4),
              Expanded(
                child: _ResultsArea(
                  state: state,
                  scrollController: _resultsScrollController,
                  onTapItem: _openPicker,
                  onPlayItem: _play,
                  onAddToPlaylist: _selectPlaylistForMusic,
                ),
              ),
            ] else
              Expanded(
                // 输入态下点内容区空白就收起键盘：不再有挡在页面上的
                // 半透明层，用户随时能回到发现页继续浏览。
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _searchFocus.unfocus,
                  child: const DiscoveryContent(),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 把联想词填进输入框，让用户还能接着改，而不是直接替人搜。
  void _fillKeyword(String value) {
    _controller.text = value;
    _controller.selection = TextSelection.collapsed(offset: value.length);
    _searchFocus.requestFocus();
  }

  Future<void> _openPicker(MusicInfo music) async {
    // 和歌单/榜单详情一致：先问存 NAS 还是存手机，不替用户决定。
    await showTrackDownloadTargetSheet(context, ref, music);
  }

  Future<void> _play(MusicInfo music) async {
    // Capture the visible page before awaiting the source check, since a new
    // search or page change may replace the results while it is pending.
    final results = List<MusicInfo>.of(
      ref.read(searchControllerProvider).response?.list ?? [music],
    );
    final available = await ensureOnlineMusicSourcesAvailable(context, [
      music.source,
    ]);
    if (!available || !mounted) return;
    final entry = PlaylistTrack.fromMusicInfo(
      music,
    ).toQueueEntry(playlistId: 'search');
    if (entry == null) return;
    // Queue only metadata. The player resolves the selected song now and
    // fetches other playback URLs only when those songs are played.
    final queue = [
      for (final result in results)
        ?PlaylistTrack.fromMusicInfo(result).toQueueEntry(playlistId: 'search'),
    ];
    openPlayer(context, returnLocation: '/');
    await ref
        .read(playerControllerProvider.notifier)
        .playFromPlaylistQueue(entry, queue);
  }

  Future<void> _selectPlaylistForMusic(MusicInfo music) async {
    final destination = await showPlaylistBrowserSheet(
      context,
      mode: PlaylistBrowserMode.addSongs,
    );
    if (!mounted || destination == null) return;

    const prefix = '/playlists/';
    if (!destination.startsWith(prefix)) return;
    final playlistId = destination.substring(prefix.length);
    final store = ref.read(localPlaylistsProvider.notifier);
    final playlist = store.byId(playlistId);
    if (playlist == null) {
      showAppToast(context, '歌单不存在或已被删除', type: AppToastType.warning);
      return;
    }

    try {
      final added = await store.addMusic(playlistId, music);
      if (!mounted) return;
      showAppToast(
        context,
        added == 0 ? '歌曲已在「${playlist.name}」中' : '已添加到「${playlist.name}」',
        type: added == 0 ? AppToastType.info : AppToastType.success,
      );
    } catch (error) {
      if (!mounted) return;
      showAppToast(context, '添加到歌单失败：$error', type: AppToastType.error);
    }
  }

  void _returnToDiscovery() {
    _controller.clear();
    _tipRequest = null;
    _suggestionDebounce?.cancel();
    _suggestions = const <String>[];
    _suggestionQuery = '';
    _dismissSearchErrorToast();
    ref.read(searchControllerProvider.notifier).resetToDiscovery();
    _releaseSearchFocus();
  }

  void _syncToolbarState(
    SearchState state, {
    required bool suggestionsVisible,
  }) {
    if (!TickerMode.valuesOf(context).enabled ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final response = state.response;
    final collections = state.collections;
    final isCollection = state.category.isCollection;
    final hasResults = isCollection
        ? (collections?.items.isNotEmpty ?? false)
        : response != null && response.list.isNotEmpty;
    final allPage = isCollection
        ? (collections?.totalPages ?? state.page)
        : (response?.allPage ?? state.page);
    final canNext =
        hasResults && state.page < (allPage > 0 ? allPage : state.page + 1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !TickerMode.valuesOf(context).enabled ||
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      final next = SearchToolbarState(
        // 输入态显示的是联想词，分页按钮挨着它只会误触，先收起来。
        visible: hasResults && !suggestionsVisible,
        page: state.page,
        loading: state.loading,
        canPrev: hasResults && state.page > 1,
        canNext: canNext,
        onPrev: () =>
            _runSearch(page: state.page - 1, scrollToTopOnSuccess: true),
        onNext: () =>
            _runSearch(page: state.page + 1, scrollToTopOnSuccess: true),
      );
      // Always refresh the callbacks as well as the visible paging values.
      // They close over the current SearchState page; keeping an older state
      // object here makes the FAB look correct while invoking a stale page.
      ref.read(searchToolbarStateProvider.notifier).state = next;
    });
  }

  void _dismissTransientRoutes() {
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(
      context,
      rootNavigator: true,
    ).popUntil((route) => route.isFirst);
  }

  void _releaseSearchFocus() {
    _searchFocus.unfocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _searchFocus.unfocus();
    });
  }

  void _handleSearchStateChanged(SearchState? previous, SearchState next) {
    if (!mounted) return;
    if (next.error != null && next.error != previous?.error) {
      _dismissSearchErrorToast();
      _searchErrorToast = showAppToast(
        context,
        next.error!,
        type: AppToastType.error,
      );
    } else if (next.error == null && previous?.error != null) {
      _dismissSearchErrorToast();
    }
  }

  void _dismissSearchErrorToast() {
    final toast = _searchErrorToast;
    _searchErrorToast = null;
    dismissAppToast(toast, showRemoveAnimation: false);
  }

  MusicSource _sourceForSearchRequest(SearchState state) {
    if (state.isSearchActive) return state.source;
    final discoverySource = ref.read(selectedDiscoverySourceProvider);
    final enabled = ref.read(settingsProvider).enabledSearchSources;
    if (enabled.contains(discoverySource)) return discoverySource;
    return state.source == MusicSource.all || !enabled.contains(state.source)
        ? MusicSource.all
        : state.source;
  }
}

/// 发现页标题右侧的「浏览」入口：排行榜 / 精选歌单 / 分类都在那一页。
///
/// 它替换了原来的「分类」按钮——分类只是浏览页的一个页签，单独给一个
/// 入口会让另外两件事看起来没有地方可去。
class _BrowseShortcut extends StatelessWidget {
  const _BrowseShortcut();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: '浏览排行榜、精选歌单与分类',
      child: Material(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: const ValueKey('discovery-browse-shortcut'),
          onTap: () => context.go('/discover/browse'),
          borderRadius: BorderRadius.circular(10),
          // 控制在 24px 高，别把标题行撑高、挤掉搜索结果的一行。
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.travel_explore_rounded,
                  size: 14,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 3),
                Text(
                  '浏览',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                    height: 1,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NativeSearchField extends StatelessWidget {
  const _NativeSearchField({
    required this.controller,
    required this.focusNode,
    required this.focused,
    required this.onSubmitted,
    required this.onClear,
    required this.onCancel,
    required this.loading,
  });

  final material.SearchController controller;
  final FocusNode focusNode;
  final bool focused;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onClear;
  final VoidCallback onCancel;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(16);
    final idleBorder = BorderSide(
      color: scheme.outlineVariant.withValues(alpha: 0.28),
    );
    final focusedBorder = BorderSide(
      color: scheme.primary.withValues(alpha: 0.55),
    );
    OutlineInputBorder border(BorderSide side) =>
        OutlineInputBorder(borderRadius: radius, borderSide: side);
    return Row(
      children: [
        Expanded(
          child: SizedBox(
            height: 48,
            child: TextField(
              key: const ValueKey('discovery-search-field'),
              controller: controller,
              focusNode: focusNode,
              textInputAction: TextInputAction.search,
              keyboardType: TextInputType.text,
              textCapitalization: TextCapitalization.none,
              textAlignVertical: TextAlignVertical.center,
              cursorColor: scheme.primary,
              style: TextStyle(
                color: scheme.onSurface,
                fontSize: 14,
                fontWeight: FontWeight.w500,
                height: 1.1,
                letterSpacing: 0,
              ),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: scheme.surfaceContainerHigh,
                hintText: '搜索歌曲、歌手、专辑',
                hintStyle: TextStyle(
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.76),
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  height: 1.1,
                ),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  color: scheme.onSurfaceVariant,
                  size: 20,
                ),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 40,
                  minHeight: 48,
                ),
                suffixIcon: _SearchTrailing(
                  controller: controller,
                  loading: loading,
                  onClear: onClear,
                ),
                suffixIconConstraints: const BoxConstraints(
                  minWidth: 36,
                  minHeight: 48,
                ),
                contentPadding: const EdgeInsetsDirectional.fromSTEB(
                  0,
                  14,
                  0,
                  14,
                ),
                border: border(idleBorder),
                enabledBorder: border(idleBorder),
                focusedBorder: border(focusedBorder),
              ),
              onSubmitted: onSubmitted,
            ),
          ),
        ),
        // 输入态给一个明确的「取消」：以前只能靠左上角那个箭头退出，
        // 没注意到就像卡在搜索里出不来。
        if (focused)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 2),
            child: TextButton(
              onPressed: onCancel,
              style: TextButton.styleFrom(
                foregroundColor: scheme.primary,
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text(
                '取消',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
            ),
          ),
      ],
    );
  }
}

class _SearchTrailing extends StatelessWidget {
  const _SearchTrailing({
    required this.controller,
    required this.loading,
    required this.onClear,
  });

  final material.SearchController controller;
  final bool loading;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: 36,
      child: Center(
        child: ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (context, value, _) {
            if (value.text.isEmpty) {
              return const SizedBox.shrink(key: ValueKey('empty'));
            }
            return IconButton(
              key: const ValueKey('clear'),
              tooltip: loading ? '取消搜索' : '清除',
              visualDensity: VisualDensity.compact,
              color: scheme.onSurfaceVariant,
              onPressed: onClear,
              icon: loading
                  ? SizedBox.square(
                      key: const ValueKey('loading-cancel'),
                      dimension: 22,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          CircularProgressIndicator(
                            strokeWidth: 2,
                            color: scheme.primary,
                          ),
                          Icon(
                            Icons.close_rounded,
                            size: 14,
                            color: scheme.onSurfaceVariant,
                          ),
                        ],
                      ),
                    )
                  : const Icon(Icons.close_rounded),
            );
          },
        ),
      ),
    );
  }
}

class _SearchSuggestionsPanel extends StatelessWidget {
  const _SearchSuggestionsPanel({
    required this.keyword,
    required this.suggestions,
    required this.onSubmit,
    required this.onComplete,
  });

  final String keyword;
  final List<String> suggestions;
  final ValueChanged<String> onSubmit;
  final ValueChanged<String> onComplete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      key: const PageStorageKey('search-suggestions-scroll'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.fromLTRB(
        12,
        2,
        12,
        ShellBottomArea.contentPadding(context, 156),
      ),
      children: [
        // 联想词可能还没回来；先把「直接搜当前输入」摆在最前，保证有入口。
        ListTile(
          minTileHeight: 54,
          contentPadding: const EdgeInsets.symmetric(horizontal: 18),
          minLeadingWidth: 34,
          leading: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.search_rounded, color: scheme.primary, size: 18),
          ),
          title: Text(
            '搜索「$keyword」',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: scheme.onSurface,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.05,
            ),
          ),
          onTap: () => onSubmit(keyword),
        ),
        for (final tip in suggestions)
          _SuggestionTile(
            text: tip,
            onTap: () => onSubmit(tip),
            onComplete: () => onComplete(tip),
          ),
      ],
    );
  }
}

class _SuggestionTile extends StatelessWidget {
  const _SuggestionTile({
    required this.text,
    required this.onTap,
    required this.onComplete,
  });

  final String text;
  final VoidCallback onTap;
  final VoidCallback onComplete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      minTileHeight: 54,
      contentPadding: const EdgeInsets.symmetric(horizontal: 18),
      minLeadingWidth: 34,
      leading: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          shape: BoxShape.circle,
        ),
        child: Icon(
          Icons.history_rounded,
          color: scheme.onSurfaceVariant,
          size: 18,
        ),
      ),
      title: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: scheme.onSurface,
          fontSize: 14.5,
          fontWeight: FontWeight.w500,
          letterSpacing: -0.05,
        ),
      ),
      trailing: IconButton(
        tooltip: '补全',
        icon: const Icon(Icons.north_west_rounded),
        iconSize: 19,
        color: scheme.onSurfaceVariant,
        visualDensity: VisualDensity.compact,
        onPressed: onComplete,
      ),
      onTap: onTap,
    );
  }
}

class _SearchPreludeArt extends StatelessWidget {
  const _SearchPreludeArt();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: 108,
      child: CustomPaint(painter: _SearchPreludePainter(scheme)),
    );
  }
}

class _SearchPreludePainter extends CustomPainter {
  const _SearchPreludePainter(this.scheme);

  final ColorScheme scheme;

  @override
  void paint(Canvas canvas, Size size) {
    final primary = scheme.primary;
    final tertiary = scheme.tertiary;
    final surface = scheme.surfaceContainerHighest;

    final prismRect = Rect.fromLTWH(
      size.width * 0.28,
      size.height * 0.3,
      size.width * 0.44,
      size.height * 0.42,
    );
    final prismPaint = Paint()
      ..style = PaintingStyle.fill
      ..color = surface.withValues(alpha: 0.64);
    final prismRadius = Radius.circular(size.width * 0.16);
    canvas.drawRRect(
      RRect.fromRectAndRadius(prismRect, prismRadius),
      prismPaint,
    );

    final lowerWavePath = Path()
      ..moveTo(size.width * 0.18, size.height * 0.58)
      ..cubicTo(
        size.width * 0.28,
        size.height * 0.38,
        size.width * 0.43,
        size.height * 0.8,
        size.width * 0.56,
        size.height * 0.52,
      )
      ..cubicTo(
        size.width * 0.68,
        size.height * 0.28,
        size.width * 0.78,
        size.height * 0.72,
        size.width * 0.86,
        size.height * 0.48,
      );
    final lowerWavePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.058
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = primary.withValues(alpha: 0.86);
    canvas.drawPath(lowerWavePath, lowerWavePaint);

    final upperWavePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.044
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = tertiary.withValues(alpha: 0.72);
    canvas.drawArc(
      Rect.fromLTWH(
        size.width * 0.16,
        size.height * 0.34,
        size.width * 0.68,
        size.height * 0.38,
      ),
      math.pi * 1.08,
      math.pi * 0.84,
      false,
      upperWavePaint,
    );

    final barPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.054
      ..strokeCap = StrokeCap.round
      ..color = tertiary.withValues(alpha: 0.82);
    final bars = <({double x, double top, double bottom})>[
      (x: 0.31, top: 0.51, bottom: 0.66),
      (x: 0.44, top: 0.41, bottom: 0.7),
      (x: 0.57, top: 0.37, bottom: 0.64),
      (x: 0.7, top: 0.47, bottom: 0.67),
    ];
    for (final bar in bars) {
      canvas.drawLine(
        Offset(size.width * bar.x, size.height * bar.top),
        Offset(size.width * bar.x, size.height * bar.bottom),
        barPaint,
      );
    }

    final glintPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.024
      ..strokeCap = StrokeCap.round
      ..color = primary.withValues(alpha: 0.36);
    canvas.drawLine(
      Offset(size.width * 0.28, size.height * 0.29),
      Offset(size.width * 0.34, size.height * 0.29),
      glintPaint,
    );
    canvas.drawLine(
      Offset(size.width * 0.31, size.height * 0.26),
      Offset(size.width * 0.31, size.height * 0.32),
      glintPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _SearchPreludePainter oldDelegate) {
    return oldDelegate.scheme != scheme;
  }
}

class _SearchLoadingStatus extends StatelessWidget {
  const _SearchLoadingStatus({
    this.title = '正在搜索',
    this.subtitle = '正在聚合多个音乐平台的结果',
  });

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return ExpressiveLoadingStatus(title: title, subtitle: subtitle);
  }
}

class _CenterStatus extends StatelessWidget {
  const _CenterStatus({
    required this.title,
    this.subtitle,
    this.art,
    this.icon,
    this.compact = false,
  });

  final String title;
  final String? subtitle;
  final Widget? art;
  final IconData? icon;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final visual =
        art ??
        Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(24),
          ),
          alignment: Alignment.center,
          child: Icon(
            icon ?? Icons.search_rounded,
            size: 34,
            color: scheme.onSurfaceVariant,
          ),
        );

    return Align(
      alignment: Alignment(0, compact ? -0.34 : -0.24),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            visual,
            SizedBox(height: art != null ? 8 : 14),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: scheme.onSurface,
                fontWeight: FontWeight.w600,
                fontSize: 17.5,
                height: 1.16,
                letterSpacing: -0.12,
              ),
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 7),
              Text(
                subtitle!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: scheme.onSurfaceVariant,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  height: 1.42,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ResultsArea extends StatelessWidget {
  const _ResultsArea({
    required this.state,
    required this.scrollController,
    required this.onTapItem,
    required this.onPlayItem,
    required this.onAddToPlaylist,
  });

  final SearchState state;
  final ScrollController scrollController;
  final ValueChanged<MusicInfo> onTapItem;
  final ValueChanged<MusicInfo> onPlayItem;
  final ValueChanged<MusicInfo> onAddToPlaylist;

  @override
  Widget build(BuildContext context) {
    if (state.category.isCollection) {
      return _CollectionResultsArea(
        state: state,
        scrollController: scrollController,
      );
    }
    if (state.loading && state.response == null) {
      return const _SearchLoadingStatus();
    }
    final response = state.response;
    if (response == null) {
      return const _CenterStatus(
        art: _SearchPreludeArt(),
        title: '即刻开始搜索',
        subtitle: '输入歌名、歌手或专辑，发现可播放与下载的版本',
      );
    }
    if (response.list.isEmpty) {
      return const _CenterStatus(
        icon: Icons.manage_search_rounded,
        title: '没有找到结果',
        subtitle: '试试更换关键词或音乐来源',
        compact: true,
      );
    }
    return ListView.separated(
      key: const PageStorageKey('search-results-scroll'),
      controller: scrollController,
      padding: EdgeInsets.fromLTRB(
        12,
        0,
        12,
        ShellBottomArea.contentPadding(context, 156),
      ),
      itemCount: response.list.length + 1,
      separatorBuilder: (_, index) =>
          index == 0 ? const SizedBox(height: 2) : const _SearchResultDivider(),
      itemBuilder: (_, index) {
        if (index == 0) {
          return _ResultsSummary(
            visibleCount: response.list.length,
            reportedTotal: response.total,
            page: state.page,
            allPage: response.allPage,
            loading: state.loading,
          );
        }
        final music = response.list[index - 1];
        return _ResultTile(
          music: music,
          onTapItem: onTapItem,
          onPlayItem: onPlayItem,
          onAddToPlaylist: onAddToPlaylist,
        );
      },
    );
  }
}

/// 专辑 / 歌单结果：卡片网格。
///
/// 与单曲列表分开渲染，因为卡片本身要拿去开详情页，不能点一下就开始播。
/// 卡片右上角的下载键是「整张存到服务器库」——走网关的 container 接口，
/// 一次提交，不必进详情页（详情要上游逐条解析，慢得多）。
class _CollectionResultsArea extends ConsumerStatefulWidget {
  const _CollectionResultsArea({
    required this.state,
    required this.scrollController,
  });

  final SearchState state;
  final ScrollController scrollController;

  @override
  ConsumerState<_CollectionResultsArea> createState() =>
      _CollectionResultsAreaState();
}

class _CollectionResultsAreaState
    extends ConsumerState<_CollectionResultsArea> {
  final Set<String> _downloading = <String>{};
  final Set<String> _downloaded = <String>{};

  SearchState get _state => widget.state;

  @override
  Widget build(BuildContext context) {
    final isAlbum = _state.category == SearchCategory.album;
    if (_state.loading && _state.collections == null) {
      return _SearchLoadingStatus(
        title: isAlbum ? '正在搜索专辑' : '正在搜索歌单',
        // 搜索本身其实几秒就回；慢的是详情解析，别让这句吓到人。
        subtitle: '通常几秒内返回，来源多时略久',
      );
    }

    final page = _state.collections;
    if (page == null) {
      return _CenterStatus(
        icon: isAlbum ? Icons.album_outlined : Icons.queue_music_rounded,
        title: isAlbum ? '按专辑查找' : '按歌单查找',
        subtitle: '输入关键词后在这里查看更多版本与合集',
        compact: true,
      );
    }
    if (page.items.isEmpty) {
      return _CenterStatus(
        icon: Icons.manage_search_rounded,
        title: isAlbum ? '没有找到专辑' : '没有找到歌单',
        subtitle: '试试更换关键词或音乐来源',
        compact: true,
      );
    }

    final client = ref.watch(gatewayClientProvider);
    return CustomScrollView(
      key: PageStorageKey<String>('search-${_state.category.code}-scroll'),
      controller: widget.scrollController,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(14, 2, 14, 6),
          sliver: SliverToBoxAdapter(
            child: _ResultsSummary(
              visibleCount: page.items.length,
              reportedTotal: page.total,
              page: _state.page,
              allPage: page.totalPages,
              loading: _state.loading,
              unit: isAlbum ? '张' : '个',
              title: isAlbum ? '找到专辑' : '找到歌单',
            ),
          ),
        ),
        if (_state.page < page.totalPages)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
              child: OutlinedButton.icon(
                key: const ValueKey('search-load-more'),
                onPressed: _state.loadingMore
                    ? null
                    : () => ref
                        .read(searchControllerProvider.notifier)
                        .loadMoreCollections(),
                icon: _state.loadingMore
                    ? const SizedBox.square(
                        dimension: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.expand_more_rounded, size: 16),
                label: Text(
                  _state.loadingMore ? '正在加载…' : '加载更多（第 ${_state.page + 1} 页）',
                ),
              ),
            ),
          ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            12,
            0,
            12,
            ShellBottomArea.contentPadding(context, 156),
          ),
          sliver: SliverGrid(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              crossAxisSpacing: 12,
              mainAxisSpacing: 14,
              childAspectRatio: 0.62,
            ),
            delegate: SliverChildBuilderDelegate((context, index) {
              final item = page.items[index];
              final itemKey = '${item.source}:${item.id}';
              return GatewayCollectionCard(
                key: ValueKey(
                  'search-${_state.category.code}-${item.source}-${item.id}',
                ),
                name: item.name,
                coverUrl: signedCoverUrl(client, item.coverPath),
                coverHeaders: client?.imageHeaders,
                subtitle: _collectionSubtitle(item),
                onTap: () => _openCollection(context, item),
                onDownload: () => _downloadCollection(item),
                downloading: _downloading.contains(itemKey),
                downloaded: _downloaded.contains(itemKey),
              );
            }, childCount: page.items.length),
          ),
        ),
      ],
    );
  }

  /// 整张入队。网关成功只是「已进服务器队列」，不用等下载完。
  Future<void> _downloadCollection(GatewayCollection item) async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) {
      showAppToast(context, '还没配置音乐网关', type: AppToastType.warning);
      return;
    }
    final itemKey = '${item.source}:${item.id}';
    if (_downloading.contains(itemKey) || _downloaded.contains(itemKey)) return;
    setState(() => _downloading.add(itemKey));
    try {
      final result = await client.saveContainer(
        // 分类 code 就是网关 kind 的取值：album / playlist。
        kind: _state.category.code,
        source: item.source,
        id: item.id,
      );
      if (!mounted) return;
      setState(() => _downloaded.add(itemKey));
      final noun = _state.category == SearchCategory.album ? '专辑' : '歌单';
      final buffer = StringBuffer();
      if (result.accepted <= 0) {
        buffer.write('$noun里的歌都已在服务器库');
      } else {
        buffer.write('已加入服务器库队列 ${result.accepted} 首');
        if (result.skipped > 0) buffer.write('，跳过 ${result.skipped} 首');
      }
      showAppToast(context, buffer.toString(), type: AppToastType.success);
    } on GatewayException catch (error) {
      if (!mounted) return;
      showAppToast(context, error.displayMessage, type: AppToastType.error);
    } catch (error) {
      if (!mounted) return;
      showAppToast(context, '整张入队失败：$error', type: AppToastType.error);
    } finally {
      if (mounted) setState(() => _downloading.remove(itemKey));
    }
  }

  /// 所有在线集合（歌单 / 专辑）都进同一个详情页。
  ///
  /// 以前歌单走 `/gateway/playlist`（简版：标题和列表糊在一起、没有封面兜底），
  /// 专辑走 `/gateway/album`，发现页的歌单又走 `/discover/playlists`——同一种
  /// 东西三套长相。现在只剩一套，入口只负责把形状对上。
  void _openCollection(BuildContext context, GatewayCollection item) {
    final source =
        musicSourceFromGateway(item.source) ??
        musicSourceFromGateway(gatewaySourceCode(_state.source));
    if (source == null) {
      showAppToast(context, '暂不支持该平台（${item.source}）', type: AppToastType.warning);
      return;
    }
    final kind = _state.category == SearchCategory.album ? 'album' : 'playlists';
    final path =
        '/discover/$kind/${source.code}/${Uri.encodeComponent(item.id)}';
    // push 而不是 go：返回时回到带着搜索结果与页码的这一页。
    context.push(path);
  }

  static String _collectionSubtitle(GatewayCollection item) {
    // 作者放前面：专辑看歌手、歌单看创建者，这是卡片上最想先知道的信息。
    // 来源放后面；修复前 creator 被 onclick 里的 JS 转义串污染、source 被
    // 误判成 local，于是显示成「服务器库 · 专辑名…」，看着像没适配。
    final parts = <String>[
      if (item.creator.isNotEmpty) item.creator,
      gatewaySourceLabel(item.source),
      if (item.trackCount > 0) '共 ${item.trackCount} 首',
    ];
    return parts.join(' · ');
  }
}

class _SearchResultDivider extends StatelessWidget {
  const _SearchResultDivider();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Divider(
      height: 1,
      thickness: 0.7,
      indent: 56,
      endIndent: 4,
      color: scheme.outlineVariant.withValues(alpha: 0.3),
    );
  }
}

class _ResultsSummary extends StatelessWidget {
  const _ResultsSummary({
    required this.visibleCount,
    required this.reportedTotal,
    required this.page,
    required this.allPage,
    required this.loading,
    this.unit = '首',
    this.title = '搜索结果',
  });

  final int visibleCount;
  final int reportedTotal;
  final int page;
  final int allPage;
  final bool loading;

  /// 计数单位：单曲是「首」，专辑/歌单是「个」。
  final String unit;

  /// 左侧标题，专辑/歌单结果会换成「找到专辑」这类说法。
  final String title;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final countLabel = reportedTotal > 0
        ? '$reportedTotal $unit'
        : '本页 $visibleCount $unit';
    final normalizedAllPage = allPage < page ? page : allPage;
    final pageLabel = normalizedAllPage > 1
        ? '$page / $normalizedAllPage'
        : '$page';
    final pageSemantics = normalizedAllPage > 1
        ? '第 $page 页，共 $normalizedAllPage 页'
        : '第 $page 页';

    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 2, 2, 4),
      child: Row(
        children: [
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: title,
                    style: TextStyle(
                      color: scheme.onSurface,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0,
                    ),
                  ),
                  TextSpan(
                    text: '  ·  $countLabel',
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 10.75,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 10),
          Semantics(
            label: pageSemantics,
            excludeSemantics: true,
            child: Container(
              height: 26,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (loading) ...[
                    SizedBox.square(
                      dimension: 11,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.7,
                        color: scheme.primary,
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    pageLabel,
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ResultTile extends ConsumerWidget {
  const _ResultTile({
    required this.music,
    required this.onTapItem,
    required this.onPlayItem,
    required this.onAddToPlaylist,
  });

  final MusicInfo music;
  final ValueChanged<MusicInfo> onTapItem;
  final ValueChanged<MusicInfo> onPlayItem;
  final ValueChanged<MusicInfo> onAddToPlaylist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Watching the per-music task (instances are reused for untouched tasks)
    // keeps progress updates from rebuilding every tile in the list.
    final task = ref.watch(
      downloadProgressProvider.select((p) => p.latestTaskForMusic(music.id)),
    );
    // 搜索结果里也要标出「已在 NAS」：同一首歌在歌单页有标记、在搜索页
    // 没有的话，用户会以为搜索页下的那一次是新的。
    final inNasLibrary = ref.watch(
      nasLibraryProvider.select(
        (value) => value.valueOrNull?.containsMusic(music) ?? false,
      ),
    );
    return SearchResultTile(
      music: music,
      onDownload: () => onTapItem(music),
      onPlay: () => onPlayItem(music),
      onAddToPlaylist: () => onAddToPlaylist(music),
      downloadTask: task,
      inNasLibrary: inNasLibrary,
    );
  }
}
