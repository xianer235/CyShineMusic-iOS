import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

/// 二级页面的返回目标表。
///
/// App 的二级页大多用 `go` 打开（替换当前路由而不是压栈），所以「返回上一页」
/// 不能只靠 `pop`：深链进来时栈里没有上一页，`pop` 会直接退出 App。这里把
/// 每个二级页该退到哪写死，返回箭头与下拉收起共用同一张表。
///
/// 返回 `null` 表示这是顶层 tab 页（发现 / 歌曲 / 设置），不提供收起。
String? shellBackLocationFor(
  String location, {
  String playlistBackLocation = '/songs',
}) {
  final path = Uri.tryParse(location)?.path ?? location;

  // 顶层 tab：没有「上一页」。
  if (path == '/' ||
      path == '/songs' ||
      path == '/playlists' ||
      path == '/settings') {
    return null;
  }

  // 发现区。浏览页是发现首页的下一层，详情再下一层；
  // 正常进入都是 push（pop 会原路退回），这里的表只作深链兜底。
  if (path == '/discover/browse') return '/';
  if (path == '/discover/category') return '/discover/browse?tab=2';
  if (path.startsWith('/discover/playlists/') ||
      path.startsWith('/discover/album/')) {
    return '/discover/browse';
  }
  if (path.startsWith('/discover/leaderboards/')) {
    final segments = path.split('/');
    if (segments.length > 4) {
      return '/discover/leaderboards/${segments[3]}';
    }
    return '/discover/browse';
  }

  // 本地歌单：详情页跟随打开它时记录的来源（歌单栏）。
  if (path.startsWith('/playlists/')) return playlistBackLocation;

  // 歌曲分支下的二级页。
  if (path == '/songs/search') return '/songs';
  // 收藏固定在歌单栏第一项，返回也回歌单栏，不要甩回音乐库。
  if (path == '/favorites') return '/playlists';
  if (path == '/downloads' || path == '/history') return '/songs';
  if (path == '/offline') return '/songs';

  // NAS 库：集合两级。
  if (path == '/nas') return '/songs';
  if (path == '/nas/collections') return '/nas';
  if (path.startsWith('/nas/collections/')) return '/nas/collections';

  // 旧网关路径（重定向瞬间可能被问到）：一律回发现首页。
  if (path.startsWith('/gateway')) return '/';

  // 设置分支。
  if (path == '/debug') return '/settings';
  if (path.startsWith('/settings/')) return '/settings';

  return null;
}

/// 收起当前二级页。
///
/// - 当前页是自己压栈打开的（发现区卡片、NAS 集合）：直接 `pop`，保留容器
///   变换的收回动画；
/// - 深链或 `go` 替换进入：`go` 到返回目标，不依赖栈。
///
/// `fromDrag` 为 true 时记一笔标记，让路由的退场动画跳过「卡片收回」——
/// 页面已经先滑出去了，再播收回会出现双重动画。
void shellDismissPage(
  BuildContext context, {
  required String location,
  required String playlistBackLocation,
  bool fromDrag = false,
}) {
  final target = shellBackLocationFor(
    location,
    playlistBackLocation: playlistBackLocation,
  );
  if (target == null) return;

  if (fromDrag) {
    PageDismissRegistry.mark(Uri.tryParse(location)?.path ?? location);
  }

  final router = GoRouter.of(context);
  final currentPath = router.routerDelegate.currentConfiguration.uri.path;
  final ownPath = Uri.tryParse(location)?.path ?? location;
  // 只有在栈顶就是本页时才 pop：`/player` 也是压栈进来的，误 pop 会把
  // 播放器一起弹掉。
  if (currentPath == ownPath && router.canPop()) {
    router.pop();
  } else {
    router.go(target);
  }
}

/// 记录「这次退场是下拉拖动触发的」。
///
/// 路由的 `skipExit` 在退场动画开始那一刻求值，用时间窗口而不是一次性消费，
/// 避免同一次退场里被多次求值时结果不一致。
abstract final class PageDismissRegistry {
  static const _window = Duration(seconds: 2);

  static String? _location;
  static DateTime? _at;

  static void mark(String location) {
    _location = location;
    _at = DateTime.now();
  }

  static bool peek(String location) {
    final at = _at;
    if (at == null || _location != location) return false;
    if (DateTime.now().difference(at) > _window) {
      clear();
      return false;
    }
    return true;
  }

  static void clear() {
    _location = null;
    _at = null;
  }
}
