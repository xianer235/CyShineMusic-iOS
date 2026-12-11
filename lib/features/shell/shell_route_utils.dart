import 'package:flutter/material.dart';

// Pure route helpers shared by the AppShell state machine (app_shell.dart)
// and the extracted shell widgets (widgets/). Kept in their own file so
// widgets/ never has to import the page file.

ColorScheme shellSchemeFor(String location, ColorScheme fallback) {
  return fallback;
}

bool isPlaylistLocation(String location) {
  return location == '/playlists' || location.startsWith('/playlists/');
}

bool isPlaylistDetailLocation(String location) {
  return location.startsWith('/playlists/') && location != '/playlists/import';
}

bool isImmersivePlaylistDetailLocation(String location) {
  final leaderboardDetail =
      location.startsWith('/discover/leaderboards/') &&
      location.split('/').length > 4;
  return isPlaylistDetailLocation(location) ||
      location.startsWith('/discover/playlists/') ||
      location.startsWith('/discover/album/') ||
      leaderboardDetail;
}

bool isDiscoveryLocation(String location) =>
    location == '/' || location.startsWith('/discover/');

bool isSongsLibraryLocation(String location) {
  return location == '/songs' || location == '/songs/search';
}

/// App 的四个顶层区。每个路由归属哪个区只在这里判断一次：底部导航（胶囊 /
/// 宽屏工具栏）和滚动收回状态机都从这里取，避免各写一份路由清单后互相漂移
/// ——历史上 `/nas`、`/offline`、`/gateway`、`/favorites` 就因为漏加而在
/// 进页面时把高亮打到了「发现」。
enum ShellSection { discovery, library, playlists, player, settings }

ShellSection shellSectionFor(String location) {
  if (isDiscoveryLocation(location)) return ShellSection.discovery;
  // 旧网关路径仍在重定向的瞬间出现，兜底归发现区，避免闪烁一次「音乐库」。
  if (location == '/gateway' ||
      location.startsWith('/gateway/categories') ||
      location.startsWith('/gateway/category')) {
    return ShellSection.discovery;
  }
  // 歌单是独立一栏：「音乐库」回答「按位置找歌」（本机 / 离线 / 服务器库），
  // 歌单回答「按用途找歌」。详情页也算歌单，因为用户看到的就是一张歌单。
  // 收藏固定在歌单栏第一项，所以它也归这一栏。
  if (isPlaylistLocation(location) || location == '/favorites') {
    return ShellSection.playlists;
  }
  if (isSongsLibraryLocation(location) ||
      // 下载中心、NAS、离线都是从「音乐库」的库范围点进去的。
      location == '/downloads' ||
      location == '/nas' ||
      location.startsWith('/nas/collections') ||
      location.startsWith('/gateway') ||
      location == '/offline') {
    return ShellSection.library;
  }
  if (location.startsWith('/settings') || location == '/debug') {
    return ShellSection.settings;
  }
  if (location == '/player') return ShellSection.player;
  return ShellSection.discovery;
}

/// 跨 tab 切换时随 `context.go` 传入的路由 extra。目标 tab 记住的可能是
/// 发现区详情页，这时它是被「切回」而不是被打开，页面应直接出现、不播放
/// 进场动画。保留的栏目通过 goBranch 切换时不需要这个标记。
class ShellTabSwitch {
  const ShellTabSwitch();
}

String normalizedPlayerReturnLocation(String primary, String fallback) {
  if (isPlayerReturnLocation(primary)) return primary;
  if (isPlayerReturnLocation(fallback)) return fallback;
  return '/songs';
}

bool isPlayerReturnLocation(String location) {
  final uri = Uri.tryParse(location);
  if (uri == null || uri.hasScheme || uri.hasAuthority) return false;
  final path = uri.path;
  if (isDiscoveryLocation(path)) return true;
  if (isPlaylistLocation(path)) return true;
  // 探索 / 歌单详情 / 存歌队列：从播放页返回时要回到音乐所在的页面。
  if (path == '/gateway' || path.startsWith('/gateway/')) return true;
  if (path.startsWith('/nas/collections')) return true;
  if (path == '/favorites') return true;
  return switch (path) {
    '/' ||
    '/downloads' ||
    '/songs' ||
    '/songs/search' ||
    '/nas' ||
    '/settings' ||
    '/settings/sources' ||
    '/settings/gateway' ||
    '/settings/webdav' ||
    '/settings/equalizer' ||
    '/debug' => true,
    _ => false,
  };
}
