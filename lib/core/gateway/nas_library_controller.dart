import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/music_info.dart';
import '../services/app_logger.dart';
import 'gateway_client.dart';
import 'gateway_identity.dart';
import 'gateway_models.dart';
import 'nas_library_index.dart';

/// NAS 音乐库索引的加载器。
///
/// 只配了网关时才有意义：没配网关返回 null，界面就不显示「已在 NAS」。
///
/// 拉库策略与 NAS 库页的分组视图一致：一页 500 首，串行翻到 `hasMore=false`。
/// 1128 首是 3 个请求、网关侧本来就是内存缓存，代价很小；比逐首查库省得多。
class NasLibraryController extends AsyncNotifier<NasLibraryIndex?> {
  static const int pageSize = 500;

  /// 防御性上限：上游若 `hasMore` 恒为 true，不至于无限翻页。
  static const int maxTracks = 20000;

  @override
  Future<NasLibraryIndex?> build() async {
    // 配置变化（换地址/换令牌）时重建，索引跟着作废。
    final client = ref.watch(gatewayClientProvider);
    if (client == null) return null;
    // 没有「看服务器库」能力时不去拉整库，避免 403 反复刷日志。
    final identity = await ref.watch(gatewayIdentityProvider.future);
    if (identity != null && !identity.has(GatewayCapability.libraryRead)) {
      return null;
    }
    return _fetch(client);
  }

  /// 查一首在线平台曲目是否已经在 NAS 库里。
  ///
  /// 索引还没加载完（或没配网关）时一律返回 false：这时界面按「未知」
  /// 处理，下载仍然可用，只是没有「已在 NAS」提示。
  bool containsMusic(MusicInfo music) =>
      state.valueOrNull?.containsMusic(music) ?? false;

  /// 存 NAS 提交成功后，把这几首直接算作「已在库」。
  ///
  /// 不重新拉整库：用户刚点完「存到 NAS」，标记要立刻变化；真正的库内容
  /// 下次进页面刷新时会自然对齐。
  void markStored(Iterable<MusicInfo> musics) {
    final current = state.valueOrNull;
    if (current == null) return;
    final next = current.withMusics(musics);
    if (identical(next, current)) return;
    state = AsyncData(next);
  }

  Future<NasLibraryIndex?> _fetch(GatewayClient client) async {
    final collected = <NasTrack>[];
    var offset = 0;
    try {
      while (collected.length < maxTracks) {
        final page = await client.libraryTracks(offset: offset, limit: pageSize);
        collected.addAll(page.tracks);
        if (!page.hasMore || page.tracks.isEmpty) break;
        offset += page.tracks.length;
      }
    } on GatewayException catch (error) {
      // 拉库失败不能影响歌单页本身：返回已拿到的部分（可能为空），
      // 界面退化成「没有已在 NAS 标记」，下载照常。
      await AppLogger.write(
        'nas-library',
        '拉取服务器库索引失败(${error.kind.name}): ${error.message}',
      );
    } catch (error) {
      await AppLogger.write('nas-library', '拉取服务器库索引异常: $error');
    }
    return NasLibraryIndex.fromTracks(collected);
  }
}

final nasLibraryProvider =
    AsyncNotifierProvider<NasLibraryController, NasLibraryIndex?>(
      NasLibraryController.new,
    );
