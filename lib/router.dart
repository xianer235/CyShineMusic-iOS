import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'features/debug/debug_log_page.dart';
import 'features/discovery/leaderboards_page.dart';
import 'features/discovery/online_playlist_detail_page.dart';
import 'features/downloads/download_center_page.dart';
import 'features/equalizer/equalizer_page.dart';
import 'features/gateway/gateway_categories_page.dart';
import 'core/gateway/gateway_track_mapper.dart';
import 'core/models/enums.dart';
import 'core/models/leaderboard_info.dart';
import 'core/models/online_collection_kind.dart';
import 'core/models/playlist_summary.dart';
import 'core/ui/container_transform.dart';
import 'core/ui/skippable_exit_transition.dart';
import 'features/playlists/online_playlist_import_page.dart';
import 'features/playlists/playlist_detail_page.dart';
import 'features/favorites/favorites_page.dart';
import 'features/playlists/playlist_management_page.dart';
import 'features/search/search_page.dart';
import 'features/settings/settings_page.dart';
import 'features/settings/advanced_settings_page.dart';
import 'features/settings/cache_management_page.dart';
import 'features/settings/playlist_backup_page.dart';
import 'features/settings/webdav_sync_page.dart';
import 'features/music_sources/music_source_page.dart';
import 'features/nas/nas_collections_page.dart';
import 'features/nas/nas_library_page.dart';
import 'features/offline/offline_page.dart';
import 'features/settings/gateway_settings_page.dart';
import 'features/shell/app_shell.dart';
import 'features/shell/player_pull_scope.dart';
import 'features/shell/shell_back_target.dart';
import 'features/shell/shell_navigation.dart';
import 'features/shell/shell_page_storage.dart';
import 'features/shell/shell_page_frame.dart';
import 'features/shell/shell_route_utils.dart';
import 'features/songs/songs_page.dart';
import 'theme/app_motion.dart';

// Exposed so app-level overlays (e.g. the startup permission dialog) can find
// a stable BuildContext after the router mounts.
final rootNavigatorKey = GlobalKey<NavigatorState>();

final appRouter = createAppRouter(navigatorKey: rootNavigatorKey);

GoRouter createAppRouter({
  String initialLocation = '/',
  GlobalKey<NavigatorState>? navigatorKey,
}) {
  GoRouter.optionURLReflectsImperativeAPIs = true;
  final tabShellKey = GlobalKey<StatefulNavigationShellState>();
  return GoRouter(
    navigatorKey: navigatorKey,
    initialLocation: initialLocation,
    // 自定义 scheme（cyshinemusic://…）由原生消费，不应该进到页面路由。
    // 万一系统 / 引擎仍把未知地址塞进来，忽略它并停在当前页，而不是
    // 弹出「no routes for location」整页错误（灵动岛按钮回 App 时遇到过）。
    onException: (_, _, _) {},
    routes: [
      ShellRoute(
        builder: (context, state, child) {
          return ShellTabNavigationScope(
            navigationKey: tabShellKey,
            child: AppShell(
              location: state.uri.path,
              routeLocation: state.uri.toString(),
              playerReturnLocation: _playerReturnLocationFromExtra(state.extra),
              playlistBackLocation: _playlistBackLocationFromUri(state.uri),
              child: child,
            ),
          );
        },
        routes: [
          StatefulShellRoute.indexedStack(
            key: tabShellKey,
            builder: (context, state, navigationShell) => navigationShell,
            branches: [
              StatefulShellBranch(
                initialLocation: '/',
                routes: [
                  GoRoute(
                    path: '/',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: SearchPage(
                          initialTab:
                              int.tryParse(
                                state.uri.queryParameters['tab'] ?? '',
                              ) ??
                              0,
                        ),
                      ),
                    ),
                  ),
                  // 「浏览」页已并进首页：排行榜 / 精选 / 分类现在是首页页签，
                  // 不再有单独的二级页。旧链接按原页签顺延一位换算过去
                  // （旧 0/1/2 = 排行榜/精选/分类 → 新 1/2/3）。
                  GoRoute(
                    path: '/discover/browse',
                    redirect: (context, state) {
                      final old =
                          int.tryParse(state.uri.queryParameters['tab'] ?? '') ??
                          0;
                      return '/?tab=${(old + 1).clamp(1, 3)}';
                    },
                  ),
                  // 分类下的歌单列表。平台由浏览页带来，这一页不再选平台。
                  GoRoute(
                    path: '/discover/category',
                    pageBuilder: (context, state) {
                      final query = state.uri.queryParameters;
                      return NoTransitionPage(
                        child: _shellPageContent(
                          state,
                          child: GatewayCategoryPlaylistsPage(
                            source: query['source'] ?? '',
                            categoryId: query['id'] ?? '',
                            categoryName: query['name'] ?? '',
                          ),
                        ),
                      );
                    },
                  ),
                  // 旧路径兼容：分类页原来是独立一页，现在并进浏览页。
                  GoRoute(
                    path: '/gateway/categories',
                    redirect: (context, state) => '/?tab=3',
                  ),
                  GoRoute(
                    path: '/gateway/category',
                    redirect: (context, state) => state.uri
                        .replace(path: '/discover/category')
                        .toString(),
                  ),
                  // 专辑详情：和歌单 / 榜单共用同一个详情页。
                  GoRoute(
                    path: '/discover/album/:source/:id',
                    pageBuilder: (context, state) {
                      final source = MusicSource.tryFromCode(
                        state.pathParameters['source'] ?? '',
                      );
                      return _containerTransformPage(
                        context,
                        key: state.pageKey,
                        location: state.matchedLocation,
                        extra: state.extra,
                        child: _shellPageContent(
                          state,
                          child: OnlinePlaylistDetailPage(
                            source: source == null || source == MusicSource.all
                                ? MusicSource.kw
                                : source,
                            playlistId: state.pathParameters['id'] ?? '',
                            kind: OnlineCollectionKind.album,
                          ),
                        ),
                      );
                    },
                  ),
                  GoRoute(
                    path: '/discover/playlists/:source/:id',
                    pageBuilder: (context, state) {
                      final source = MusicSource.tryFromCode(
                        state.pathParameters['source'] ?? '',
                      );
                      final id = state.pathParameters['id'] ?? '';
                      return _containerTransformPage(
                        context,
                        key: state.pageKey,
                        location: state.matchedLocation,
                        extra: state.extra,
                        child: _shellPageContent(
                          state,
                          child: OnlinePlaylistDetailPage(
                            source: source == null || source == MusicSource.all
                                ? MusicSource.kw
                                : source,
                            playlistId: id,
                            summary: _routePayload<PlaylistSummary>(
                              state.extra,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  GoRoute(
                    path: '/discover/leaderboards/:source',
                    pageBuilder: (context, state) {
                      final source = MusicSource.tryFromCode(
                        state.pathParameters['source'] ?? '',
                      );
                      return _fadeThroughPage(
                        context,
                        key: state.pageKey,
                        location: state.matchedLocation,
                        extra: state.extra,
                        child: _shellPageContent(
                          state,
                          child: LeaderboardsPage(
                            source: source == null || source == MusicSource.all
                                ? MusicSource.kw
                                : source,
                          ),
                        ),
                      );
                    },
                  ),
                  GoRoute(
                    path: '/discover/leaderboards/:source/:id',
                    pageBuilder: (context, state) {
                      final source = MusicSource.tryFromCode(
                        state.pathParameters['source'] ?? '',
                      );
                      final resolvedSource =
                          source == null || source == MusicSource.all
                          ? MusicSource.kw
                          : source;
                      final id = state.pathParameters['id'] ?? '';
                      final board = _routePayload<LeaderboardSummary>(
                        state.extra,
                      );
                      return _containerTransformPage(
                        context,
                        key: state.pageKey,
                        location: state.matchedLocation,
                        extra: state.extra,
                        child: _shellPageContent(
                          state,
                          child: OnlinePlaylistDetailPage(
                            source: resolvedSource,
                            playlistId: id,
                            kind: OnlineCollectionKind.leaderboard,
                            summary: board == null
                                ? null
                                : PlaylistSummary(
                                    id: board.boardId,
                                    name: board.name,
                                    source: board.source,
                                    coverUrl: board.coverUrl,
                                  ),
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
              StatefulShellBranch(
                initialLocation: '/songs',
                routes: [
                  GoRoute(
                    path: '/downloads',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: DownloadCenterPage(
                          initialTab:
                              state.uri.queryParameters['tab'] == 'server'
                              ? 1
                              : 0,
                        ),
                      ),
                    ),
                  ),
                  GoRoute(path: '/history', redirect: (_, _) => '/downloads'),
                  GoRoute(
                    path: '/songs',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(state, child: const SongsPage()),
                    ),
                  ),
                  GoRoute(
                    path: '/songs/search',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: const SongsPage(searchMode: true),
                      ),
                    ),
                  ),
                  // NAS 音乐库：读网关，和本机扫描的 /songs 并列同一个 tab。
                  GoRoute(
                    path: '/nas',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: const NasLibraryPage(),
                      ),
                    ),
                  ),
                  // 离线音乐：已下载到手机的曲目，断网可听。
                  GoRoute(
                    path: '/offline',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: const OfflinePage(),
                      ),
                    ),
                  ),
                  // 集合（music-dl 的 collections）：只读浏览，与 NAS 库同一个 tab。
                  GoRoute(
                    path: '/nas/collections',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: const NasCollectionsPage(),
                      ),
                    ),
                  ),
                  GoRoute(
                    path: '/nas/collections/:id',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: NasCollectionSongsPage(
                          collectionId: state.pathParameters['id'] ?? '',
                          title: state.uri.queryParameters['title'] ?? '',
                        ),
                      ),
                    ),
                  ),
                  // 「探索全网」已删除：搜索在发现页、榜单与分类在浏览页、
                  // 存歌队列在下载中心。旧链接与其子页面统一转新位置。
                  GoRoute(
                    path: '/gateway',
                    redirect: (context, state) => '/',
                  ),
                  GoRoute(
                    path: '/gateway/downloads',
                    redirect: (context, state) => '/downloads?tab=server',
                  ),
                  GoRoute(
                    path: '/gateway/album',
                    redirect: (context, state) =>
                        _legacyCollectionRedirect(state, 'album'),
                  ),
                  GoRoute(
                    path: '/gateway/playlist',
                    redirect: (context, state) =>
                        _legacyCollectionRedirect(state, 'playlist'),
                  ),
                  GoRoute(
                    path: '/gateway/toplist',
                    redirect: (context, state) =>
                        _legacyCollectionRedirect(state, 'toplist'),
                  ),
                ],
              ),
              // 歌单：独立一栏。「歌曲」管位置（本机 / 离线 / 服务器库），
              // 歌单管用途；两者不合并，否则同一首歌在三个位置各出现一次。
              StatefulShellBranch(
                initialLocation: '/playlists',
                routes: [
                  GoRoute(
                    path: '/playlists',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: const PlaylistManagementPage(),
                      ),
                    ),
                  ),
                  // 我的收藏：固定在歌单栏第一项，纯本地数据，与上游账号无关。
                  GoRoute(
                    path: '/favorites',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: const FavoritesPage(),
                      ),
                    ),
                  ),
                  GoRoute(
                    path: '/playlists/import',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: const OnlinePlaylistImportPage(),
                      ),
                    ),
                  ),
                  GoRoute(
                    path: '/playlists/:id',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: PlaylistDetailPage(
                          playlistId: state.pathParameters['id'] ?? '',
                          returnLocation: state.uri.toString(),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              StatefulShellBranch(
                initialLocation: '/settings',
                routes: [
                  GoRoute(
                    path: '/settings',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: const SettingsPage(),
                      ),
                    ),
                  ),
                  GoRoute(
                    path: '/settings/sources',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: const MusicSourcePage(),
                      ),
                    ),
                  ),
                  GoRoute(
                    path: '/settings/gateway',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: const GatewaySettingsPage(),
                      ),
                    ),
                  ),
                  GoRoute(
                    path: '/settings/cache',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: const CacheManagementPage(),
                      ),
                    ),
                  ),
                  GoRoute(
                    path: '/settings/backup',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: const PlaylistBackupPage(),
                      ),
                    ),
                  ),
                  GoRoute(
                    path: '/settings/webdav',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: const WebDavSyncPage(),
                      ),
                    ),
                  ),
                  GoRoute(
                    path: '/settings/advanced',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: const AdvancedSettingsPage(),
                      ),
                    ),
                  ),
                  GoRoute(
                    path: '/settings/equalizer',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: const EqualizerPage(),
                      ),
                    ),
                  ),
                  GoRoute(
                    path: '/debug',
                    pageBuilder: (context, state) => NoTransitionPage(
                      child: _shellPageContent(
                        state,
                        child: const DebugLogPage(),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          GoRoute(
            path: '/player',
            // The player overlays all three retained tab navigators.
            pageBuilder: (context, state) => CustomTransitionPage<void>(
              opaque: false,
              transitionDuration: Duration.zero,
              reverseTransitionDuration: Duration.zero,
              transitionsBuilder: (_, animation, secondaryAnimation, child) =>
                  child,
              child: const _PlayerRouteBackdrop(),
            ),
          ),
        ],
      ),
    ],
  );
}

Widget _shellPageContent(GoRouterState state, {required Widget child}) {
  return ShellPageFrame(
    location: state.matchedLocation,
    playlistBackLocation: _playlistBackLocationFromUri(state.uri),
    child: ShellPageStorage(child: child),
  );
}

/// 旧版网关详情链接（`?source=&id=`）转到统一详情页的路径形式。
///
/// 探索全网的搜索结果与分类卡片曾经直接给 `/gateway/playlist?id=…` 这类
/// 地址，页面删掉之后这些深链仍可能从浏览器历史、收藏里回来；这里做一次
/// 形态转换，而不是直接 404。
String _legacyCollectionRedirect(GoRouterState state, String kind) {
  final query = state.uri.queryParameters;
  final source = musicSourceFromGateway(query['source'] ?? '');
  final id = (query['id'] ?? '').trim();
  if (source == null || id.isEmpty) return '/?tab=2';
  final encodedId = Uri.encodeComponent(id);
  return switch (kind) {
    'album' => '/discover/album/${source.code}/$encodedId',
    'toplist' => '/discover/leaderboards/${source.code}/$encodedId',
    _ => '/discover/playlists/${source.code}/$encodedId',
  };
}

class _PlayerRouteBackdrop extends StatelessWidget {
  const _PlayerRouteBackdrop();
  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) PlayerPullScope.maybeOf(context)?.onClose();
    },
    child: const SizedBox.shrink(),
  );
}

/// 发现页卡片 → 歌单/榜单详情：页面从被点击的卡片矩形展开（M3 container
/// transform），封面 Hero 沿同一条曲线飞到头图；返回时原路收回。起点随
/// extra 传入，没有起点（深链、预览弹窗）时退化为整页淡入；从别的 tab
/// 切回（[ShellTabSwitch]）时直接出现。
///
/// 路由时长同时驱动页面容器与封面 Hero，两者共用 [AppMotion.long] /
/// [AppMotion.medium]。
CustomTransitionPage<void> _containerTransformPage(
  BuildContext context, {
  required LocalKey key,
  required String location,
  required Object? extra,
  required Widget child,
}) {
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  final origin = extra is ContainerTransformExtra ? extra.origin : null;
  return CustomTransitionPage<void>(
    key: key,
    transitionDuration: reduceMotion || extra is ShellTabSwitch
        ? Duration.zero
        : AppMotion.long,
    reverseTransitionDuration: reduceMotion ? Duration.zero : AppMotion.medium,
    transitionsBuilder: (_, animation, _, child) => SkippableExitTransition(
      animation: animation,
      skipExit: (exitContext) =>
          _leavesDiscovery(exitContext) || PageDismissRegistry.peek(location),
      child: ContainerTransformTransition(
        animation: animation,
        origin: origin,
        child: child,
      ),
    ),
    child: child,
  );
}

/// 发现页「查看全部」→ 排行榜列表：整页淡入并轻微上浮，返回时淡出；从别的
/// tab 切回（[ShellTabSwitch]）时直接出现。
/// AppShell 对发现区各路由之间不做切换动画，这里的过渡是唯一的。
CustomTransitionPage<void> _fadeThroughPage(
  BuildContext context, {
  required LocalKey key,
  required String location,
  required Object? extra,
  required Widget child,
}) {
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  return CustomTransitionPage<void>(
    key: key,
    transitionDuration: reduceMotion || extra is ShellTabSwitch
        ? Duration.zero
        : AppMotion.medium,
    reverseTransitionDuration: reduceMotion ? Duration.zero : AppMotion.short,
    transitionsBuilder: (_, animation, _, child) {
      final eased = animation.drive(CurveTween(curve: AppMotion.emphasized));
      return SkippableExitTransition(
        animation: animation,
        skipExit: (exitContext) =>
            _leavesDiscovery(exitContext) || PageDismissRegistry.peek(location),
        child: FadeTransition(
          opacity: eased,
          child: SlideTransition(
            position: eased.drive(
              Tween<Offset>(begin: const Offset(0, 0.03), end: Offset.zero),
            ),
            child: child,
          ),
        ),
      );
    },
    child: child,
  );
}

/// 发现区页面退场时，新位置已不在发现区（切到了别的 tab）：这是整体替换
/// 而不是返回，直接隐藏，不播放收回动画——新 tab 由 AppShell 自己过渡。
/// 系统返回键 pop 时 GoRouter 尚未更新位置，仍在发现区，照常收回。
bool _leavesDiscovery(BuildContext context) {
  final location = GoRouter.of(context).routerDelegate.currentConfiguration;
  return !isDiscoveryLocation(location.uri.path);
}

/// 路由 extra 既可能是裸的业务对象，也可能包在 [ContainerTransformExtra] 里。
T? _routePayload<T extends Object>(Object? extra) {
  return switch (extra) {
    T payload => payload,
    ContainerTransformExtra(payload: T payload) => payload,
    _ => null,
  };
}

String _playerReturnLocationFromExtra(Object? extra) {
  if (extra is String && isPlayerReturnLocation(extra)) return extra;
  return '/songs';
}

String _playlistBackLocationFromUri(Uri uri) {
  if (uri.path == '/playlists/import') return '/playlists';
  // 歌单详情现在都从「歌单」这一栏进，返回就是歌单列表。旧链接里带的
  // `?from=manage` 不再需要，但留着不解析，免得历史深链报错。
  if (uri.path.startsWith('/playlists/')) return '/playlists';
  return '/songs';
}
