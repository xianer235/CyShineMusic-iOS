import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/ui/app_toast.dart';
import '../../core/ui/car_display_layout.dart';
import '../offline/offline_page.dart';
import '../offline/offline_store.dart';
import '../shell/shell_bottom_area.dart';
import 'widgets/settings_action.dart';

/// 设置 → 下载与离线 → 缓存管理。
///
/// 只统计两类**真正能清**的东西：
///   · 封面/图片缓存：`cached_network_image` 的磁盘目录 + 播放器落盘的
///     `media_art`（锁屏封面），清掉只会让图片重新下载；
///   · 离线音乐：手机里存下来的歌，这里是跳去 `/offline` 逐条管理，
///     不在这里做「一键全删」—— 那是不可逆动作，放在专门的页面更稳妥。
///
/// 不放「临时文件」：iOS 的 tmp 由系统在空间紧张时自动回收，我们再去删
/// 容易误伤正在下载的任务（`.partial` 文件就在 tmp 里）。
class CacheManagementPage extends ConsumerStatefulWidget {
  const CacheManagementPage({super.key});

  @override
  ConsumerState<CacheManagementPage> createState() =>
      _CacheManagementPageState();
}

class _CacheManagementPageState extends ConsumerState<CacheManagementPage> {
  int? _imageBytes;
  int? _offlineBytes;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_measure());
  }

  Future<void> _measure() async {
    final cache = await getTemporaryDirectory();
    final docs = await getApplicationDocumentsDirectory();
    final image = await _dirSize(
      Directory(p.join(cache.path, 'libCachedImageData')),
    );
    final art = await _dirSize(Directory(p.join(cache.path, 'media_art')));
    final offline = await _dirSize(Directory(p.join(docs.path, 'Offline')));
    if (!mounted) return;
    setState(() {
      _imageBytes = image + art;
      _offlineBytes = offline;
    });
  }

  Future<void> _clearImages() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final cache = await getTemporaryDirectory();
      for (final name in const ['libCachedImageData', 'media_art']) {
        final dir = Directory(p.join(cache.path, name));
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      }
      // 内存里那层图片缓存在同一进程里还活着，不一起清会出现
      // 「文件删了但封面还在」的错觉。
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      await _measure();
      if (!mounted) return;
      showAppToast(context, '已清理图片缓存', type: AppToastType.success);
    } on Object catch (error) {
      if (mounted) {
        showAppToast(context, '清理失败：$error', type: AppToastType.error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<int> _dirSize(Directory dir) async {
    if (!await dir.exists()) return 0;
    var total = 0;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File) {
          total += await entity.length();
        } else if (entity is Directory) {
          total += await _dirSize(entity);
        }
      }
    } on FileSystemException {
      // 统计只用于展示，读不到的目录按 0 处理，不影响清理动作。
    }
    return total;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final offlineCount = ref.watch(offlineStoreProvider).length;
    return Scaffold(
      body: CustomScrollView(
        key: const PageStorageKey('cache-management-scroll'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              24,
              2,
              24,
              ShellBottomArea.contentPadding(context, 126),
            ),
            sliver: SliverToBoxAdapter(
              child: Center(
                child: ConstrainedBox(
                  constraints: CarDisplayLayout.contentConstraints(
                    context,
                    maxWidth: 640,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SettingsCard(
                        title: '可以清理的',
                        children: [
                          SettingsAction(
                            key: const ValueKey('clear-image-cache'),
                            icon: Icons.image_outlined,
                            title: '封面与图片缓存',
                            subtitle: _busy
                                ? '正在清理…'
                                : '${_label(_imageBytes)} · 点一下清掉，图片会重新下载',
                            trailing: Icons.delete_outline_rounded,
                            onTap: _clearImages,
                          ),
                          SettingsAction(
                            key: const ValueKey('manage-offline-cache'),
                            icon: Icons.offline_pin_outlined,
                            title: '离线音乐',
                            subtitle:
                                '$offlineCount 首 · ${_label(_offlineBytes)} · 去离线上页逐条管理',
                            trailing: Symbols.chevron_right,
                            onTap: () => context.go('/offline'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        '临时文件（下载中的 .partial、系统缓存）不在这里列：'
                        '它们由系统按空间自动回收，手动删可能打断正在进行的下载。',
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 12,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _label(int? bytes) {
    if (bytes == null) return '正在统计…';
    return formatBytes(bytes);
  }
}
