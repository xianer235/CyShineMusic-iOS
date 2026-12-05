import 'dart:async';

import '../../../core/models/playlist_summary.dart';
import '../../../core/sdk/playlist_catalog_sdk.dart';
import '../../../core/services/app_logger.dart';

String discoveryPlaylistDetailPath(PlaylistSummary summary) =>
    '/discover/playlists/${summary.source.code}/${summary.id}';

/// 这个错误是不是「该音源本来就没有歌单」，而不是真的出错。
bool discoveryIsUnavailable(Object error) =>
    error is PlaylistCatalogUnavailable;

/// 给用户看的一句话。
///
/// 上游接口挂掉时 `DioException` 会带一整段英文（状态码、请求地址、建议），
/// 直接摊在页面上既看不懂也刷屏。这里只给一句人话，原文写进日志备查。
String discoveryFriendlyError(Object error) {
  if (error is PlaylistCatalogUnavailable) {
    return '${error.source.label}暂时没有可用的精选歌单，换个音源试试';
  }
  unawaited(AppLogger.write('discovery', '精选歌单加载失败: $error'));
  return '精选歌单加载失败，请稍后重试';
}
