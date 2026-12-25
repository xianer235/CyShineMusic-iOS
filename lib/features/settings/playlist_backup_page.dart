import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_identity.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/sync/favorites_backup_controller.dart';
import '../../core/sync/playlist_backup_controller.dart';
import '../../core/sync/playlist_mirror_controller.dart';
import '../../core/ui/app_toast.dart';
import '../../core/ui/car_display_layout.dart';
import '../shell/shell_bottom_area.dart';
import 'widgets/settings_action.dart';

/// 设置 → 其他 → 歌单备份到服务器。
///
/// 这一页有两件**完全不同**的事，原来的界面把它们并排放着、各自一句术语，
/// 用户分不清「备份」和「同步到 music-dl」差在哪，也不知道备份失败该去哪改：
///
///   1. 备份：把歌单**清单**（歌名、来源、顺序）存到网关，换手机能捞回来。
///      不含音频文件，整份只有几十 KB。
///   2. 同步到电脑端：把歌单里**能在线播放**的歌写进 music-dl，
///      电脑网页端按「集合」能看到。本地导入和离线副本没有在线来源，不参与。
///
/// 所以这一页按「先备份、后同步、最后告诉你备份存哪」三张卡排，
/// 顶部先一句话说明两者的差别。
class PlaylistBackupPage extends ConsumerStatefulWidget {
  const PlaylistBackupPage({super.key});

  @override
  ConsumerState<PlaylistBackupPage> createState() => _PlaylistBackupPageState();
}

class _PlaylistBackupPageState extends ConsumerState<PlaylistBackupPage> {
  bool _manualBusy = false;
  bool _mirrorBusy = false;

  /// 网关报告的备份存储状态；null 表示没读到（没配网关、旧版网关或请求失败）。
  GatewayStorage? _storage;
  bool _storageBusy = false;
  String? _storageError;

  @override
  void initState() {
    super.initState();
    unawaited(_loadStorage());
  }

  /// 问一次网关「备份目录能不能用」。
  ///
  /// 备份失败时用户最想知道的是「为什么」和「去哪改」，光看一句
  /// 「服务器没有开启数据目录」只能靠猜。healthz 里的 storage 段回答了它。
  Future<void> _loadStorage() async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) {
      if (mounted) {
        setState(() {
          _storage = null;
          _storageError = null;
          _storageBusy = false;
        });
      }
      return;
    }
    setState(() => _storageBusy = true);
    try {
      final health = await client.health();
      if (!mounted) return;
      setState(() {
        _storage = health.storage;
        _storageError = null;
      });
    } on GatewayException catch (error) {
      if (!mounted) return;
      setState(() => _storageError = error.displayMessage);
    } catch (error) {
      if (!mounted) return;
      setState(() => _storageError = '$error');
    } finally {
      if (mounted) setState(() => _storageBusy = false);
    }
  }

  Future<void> _mirrorNow() async {
    if (_mirrorBusy) return;
    setState(() => _mirrorBusy = true);
    try {
      await ref
          .read(playlistMirrorControllerProvider.notifier)
          .syncNow(silent: false);
      if (!mounted) return;
      showAppToast(
        context,
        '已同步到电脑端',
        type: AppToastType.success,
      );
    } on GatewayException catch (error) {
      if (!mounted) return;
      showAppToast(context, error.displayMessage, type: AppToastType.error);
    } catch (error) {
      if (!mounted) return;
      showAppToast(context, '$error', type: AppToastType.error);
    } finally {
      if (mounted) setState(() => _mirrorBusy = false);
    }
  }

  Future<void> _syncNow() async {
    if (_manualBusy) return;
    setState(() => _manualBusy = true);
    try {
      await ref.read(playlistBackupControllerProvider.notifier).syncNow();
      if (!mounted) return;
      showAppToast(context, '歌单已备份', type: AppToastType.success);
      // 备份成功后顺手刷新一次存储状态：目录刚被建出来时这里会有变化。
      unawaited(_loadStorage());
    } on GatewayException catch (error) {
      if (!mounted) return;
      showAppToast(context, error.displayMessage, type: AppToastType.error);
      unawaited(_loadStorage());
    } catch (error) {
      if (!mounted) return;
      showAppToast(context, '$error', type: AppToastType.error);
    } finally {
      if (mounted) setState(() => _manualBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final value = ref.watch(playlistBackupControllerProvider);
    final backup = value.valueOrNull;
    final favoritesBackup = ref
        .watch(favoritesBackupControllerProvider)
        .valueOrNull;
    final mirror = ref.watch(playlistMirrorControllerProvider).valueOrNull;
    final gatewayReady = ref.watch(gatewayClientProvider) != null;
    final identity = ref.watch(gatewayIdentityProvider).valueOrNull;
    // 身份未知（老网关 / 读取中）按有权限处理；游客没有对应能力时收掉入口。
    final canBackup = identity == null || identity.canBackup;
    final canWriteLibrary = identity == null || identity.canLibraryWrite;
    final busy = _manualBusy || (backup?.busy ?? false);
    final backupError = _friendlyError(backup?.errorMessage);
    final favoritesError = _friendlyError(favoritesBackup?.errorMessage);

    return Scaffold(
      body: CustomScrollView(
        key: const PageStorageKey('playlist-backup-scroll'),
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
                      const _DifferenceCard(),
                      const SizedBox(height: 16),
                      if (!canBackup)
                        _NoticeCard(
                          text:
                              '当前身份是「${identity.displayLabel}」，'
                              '没有云备份权限。让主人在网关管理页 /admin 打开'
                              '「个人云备份」，或改用主人令牌。',
                        ),
                      if (!canBackup) const SizedBox(height: 16),
                      if (canBackup)
                        SettingsCard(
                          title: '备份（换手机用）',
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                              child: Text(
                                _spaceLabel(identity),
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant,
                                  fontSize: 12,
                                  height: 1.45,
                                ),
                              ),
                            ),
                            SettingsSwitchAction(
                              key: const ValueKey('playlist-backup-toggle'),
                              icon: Icons.backup_outlined,
                              title: '自动备份',
                              subtitle: gatewayReady
                                  ? _backupSubtitle(backup)
                                  : '先在上面的「音乐网关」里填地址和令牌',
                              value: backup?.enabled ?? false,
                              onChanged: (next) {
                                if (next && !gatewayReady) {
                                  showAppToast(
                                    context,
                                    '先在上面的「音乐网关」里填地址和令牌',
                                    type: AppToastType.error,
                                  );
                                  return;
                                }
                                ref
                                    .read(
                                      playlistBackupControllerProvider.notifier,
                                    )
                                    .setEnabled(next);
                              },
                            ),
                            SettingsAction(
                              key: const ValueKey('playlist-backup-sync-now'),
                              icon: Icons.upload_rounded,
                              title: busy ? '正在备份…' : '现在备份一次',
                              subtitle: '手机和服务器上各留一份，都有的歌单取新的那版',
                              trailing: Symbols.upload,
                              onTap: () {
                                if (busy) return;
                                if (!gatewayReady) {
                                  showAppToast(
                                    context,
                                    '先在上面的「音乐网关」里填地址和令牌',
                                    type: AppToastType.error,
                                  );
                                  return;
                                }
                                _syncNow();
                              },
                            ),
                            if (backupError.isNotEmpty)
                              _ProblemAction(
                                key: const ValueKey('playlist-backup-error'),
                                title: '上次备份没成功',
                                detail: backupError,
                              ),
                            SettingsSwitchAction(
                              key: const ValueKey(
                                'favorites-backup-toggle',
                              ),
                              icon: Icons.favorite_border_rounded,
                              title: '收藏歌曲自动备份',
                              subtitle: gatewayReady
                                  ? _favoritesBackupSubtitle(favoritesBackup)
                                  : '先在上面的「音乐网关」里填地址和令牌',
                              value: favoritesBackup?.enabled ?? true,
                              onChanged: (next) {
                                if (!gatewayReady) {
                                  showAppToast(
                                    context,
                                    '先在上面的「音乐网关」里填地址和令牌',
                                    type: AppToastType.error,
                                  );
                                  return;
                                }
                                ref
                                    .read(
                                      favoritesBackupControllerProvider
                                          .notifier,
                                    )
                                    .setEnabled(next);
                              },
                            ),
                            if (favoritesError.isNotEmpty)
                              _ProblemAction(
                                key: const ValueKey(
                                  'favorites-backup-error',
                                ),
                                title: '收藏备份没成功',
                                detail: favoritesError,
                              ),
                          ],
                        ),
                      const SizedBox(height: 16),
                      if (canWriteLibrary)
                        SettingsCard(
                          title: '同步到电脑端（music-dl）',
                          children: [
                            SettingsSwitchAction(
                              key: const ValueKey('playlist-mirror-toggle'),
                              icon: Icons.desktop_windows_outlined,
                              title: '把歌单也放到电脑上',
                              subtitle: !gatewayReady
                                  ? '先在上面的「音乐网关」里填地址和令牌'
                                  : mirror?.needsGatewayUpgrade == true
                                  ? '网关版本偏旧，升级到 v0.6.0 以上才能写歌单'
                                  : _mirrorSubtitle(mirror),
                              value: mirror?.enabled ?? false,
                              onChanged: (next) {
                                if (next && !gatewayReady) {
                                  showAppToast(
                                    context,
                                    '先在上面的「音乐网关」里填地址和令牌',
                                    type: AppToastType.error,
                                  );
                                  return;
                                }
                                ref
                                    .read(
                                      playlistMirrorControllerProvider.notifier,
                                    )
                                    .setEnabled(next);
                              },
                            ),
                            SettingsAction(
                              key: const ValueKey('playlist-mirror-sync-now'),
                              icon: Icons.sync_rounded,
                              title: _mirrorBusy || (mirror?.busy ?? false)
                                  ? '正在同步…'
                                  : '现在同步一次',
                              subtitle: '只放能在线播放的歌；手机里的本地文件不跟着走',
                              trailing: Symbols.sync,
                              onTap: () {
                                if (_mirrorBusy || mirror?.busy == true) return;
                                if (!gatewayReady || mirror?.enabled != true) {
                                  showAppToast(
                                    context,
                                    !gatewayReady
                                        ? '先在上面的「音乐网关」里填地址和令牌'
                                        : '先打开「把歌单也放到电脑上」',
                                    type: AppToastType.error,
                                  );
                                  return;
                                }
                                _mirrorNow();
                              },
                            ),
                            if (mirror?.errorMessage != null)
                              _ProblemAction(
                                key: const ValueKey('playlist-mirror-error'),
                                title: '上次同步没成功',
                                detail: _friendlyError(mirror?.errorMessage),
                              ),
                          ],
                        ),
                      if (canWriteLibrary) const SizedBox(height: 16),
                      SettingsCard(
                        title: '备份存在哪',
                        children: [
                          SettingsAction(
                            key: const ValueKey('playlist-backup-storage'),
                            icon: _storageIcon,
                            title: _storageTitle(gatewayReady),
                            subtitle: _storageSubtitle(gatewayReady),
                            trailing: Icons.info_outline_rounded,
                            onTap: () {
                              if (!gatewayReady) {
                                showAppToast(
                                  context,
                                  '先在上面的「音乐网关」里填地址和令牌',
                                  type: AppToastType.error,
                                );
                                return;
                              }
                              unawaited(_showStorageHelp());
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        '歌单里存的是「哪首歌、来自哪个源」，不含音频文件，'
                        '整份通常只有几十 KB。手机丢了、换新机、重装 App，'
                        '在新手机上打开「自动备份」，歌单会自己回来。',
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

  IconData get _storageIcon {
    if (_storageBusy) return Icons.hourglass_empty_rounded;
    if (_storage?.ready == true) return Icons.folder_shared_outlined;
    return Icons.folder_off_outlined;
  }

  String _storageTitle(bool gatewayReady) {
    if (!gatewayReady) return '还没连接网关';
    if (_storageBusy) return '正在读取…';
    if (_storageError != null) return '读不到备份位置';
    if (_storage == null) return '网关没有报告备份位置';
    if (_storage!.ready) return '备份位置可用';
    return _storage!.configured ? '备份位置写不进去' : '网关没有开备份位置';
  }

  String _storageSubtitle(bool gatewayReady) {
    if (!gatewayReady) return '填好网关地址和令牌后，这里会显示备份文件存在哪';
    if (_storageBusy) return '问一下网关就知道了';
    if (_storageError != null) return _storageError!;
    final storage = _storage;
    if (storage == null) {
      // 网关 ≥ v0.6.4 才有这一段；旧版只能提示升级。
      return '这台网关版本偏旧，升级后这里会显示具体目录';
    }
    if (storage.ready) {
      return storage.path.isEmpty ? '点一下看具体位置' : storage.path;
    }
    if (!storage.configured) {
      return '备份存不进去。点一下看怎么改（一行 compose）';
    }
    return '${storage.problem}。点一下看怎么改';
  }

  /// 打不开备份位置时的说明：给可直接粘贴的 compose 片段。
  Future<void> _showStorageHelp() async {
    final storage = _storage;
    final needsDataDir = storage == null || !storage.configured;
    final lines = needsDataDir
        ? const [
            '网关默认不存任何东西，要在 NAS 的 compose 里给它一个目录。',
            '打开你的 compose 文件，在 gateway 服务下加两行：',
          ]
        : const [
            '目录是有的，但容器里的网关用户（uid 10001）写不进去。',
            '如果你用的是 bind mount（宿主机上的普通文件夹），把这个文件夹交给它：',
          ];
    const code = '''services:
  gateway:
    environment:
      GATEWAY_DATA_DIR: /data      # 备份存到这个目录
    volumes:
      - gateway-state:/data        # 用命名卷，权限自动对

volumes:
  gateway-state:''';
    const chown = 'sudo chown -R 10001:10001 ./你的数据目录';

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final scheme = Theme.of(sheetContext).colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  needsDataDir ? '开一个备份位置' : '修一下目录权限',
                  style: Theme.of(
                    sheetContext,
                  ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 14),
                for (final line in lines)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      line,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.45,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                _CodeBlock(
                  code: needsDataDir ? code : chown,
                  label: needsDataDir ? 'compose 片段' : '命令',
                ),
                if (needsDataDir) ...[
                  const SizedBox(height: 10),
                  Text(
                    '改完执行 docker compose up -d，网关会换成新版镜像，'
                    '这个页面重新打开即可看到「备份位置可用」。',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.45,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () async {
                          await Clipboard.setData(
                            ClipboardData(text: needsDataDir ? code : chown),
                          );
                          if (!sheetContext.mounted) return;
                          Navigator.of(sheetContext).pop();
                          if (!mounted) return;
                          showAppToast(
                            context,
                            '已复制',
                            type: AppToastType.success,
                          );
                        },
                        icon: const Icon(Icons.copy_rounded, size: 18),
                        label: const Text('复制'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(sheetContext).pop(),
                        child: const Text('知道了'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 把服务端的错误翻译成「下一步该在哪改」。
  ///
  /// 网关 ≥ v0.6.4 已经把两种失败分开报（没配目录 / 目录写不进），
  /// 这里只兜住旧版网关那句笼统的「没有开启数据目录」。
  String _friendlyError(String? raw) {
    final text = raw ?? '';
    if (text.contains('GATEWAY_DATA_DIR') || text.contains('数据目录')) {
      return '网关没开备份位置。在 NAS 的 compose 里给 gateway 加 '
          'GATEWAY_DATA_DIR: /data 和 gateway-state:/data，'
          '再 docker compose up -d。\n'
          '只想让电脑端看到歌单的话，打开下面的「同步到电脑端」就行，'
          '那条路不需要这个目录。';
    }
    if (text.contains('10001') || text.contains('权限')) {
      return '$text\n\n'
          '容器里的网关以 uid 10001 运行。bind mount 的目录要先 '
          'chown 10001:10001，或者改用命名卷 gateway-state。';
    }
    return text;
  }

  String _spaceLabel(GatewayIdentity? identity) {
    if (identity == null) return '云备份到服务器上你自己的空间，互相看不到。';
    if (identity.isOwner) return '云备份到主人的空间，其他游客看不到。';
    return '云备份到你的空间（${identity.name}），别人看不到。';
  }

  String _favoritesBackupSubtitle(FavoritesBackupState? backup) {
    if (backup == null) return '准备中…';
    if (!backup.enabled) return '关闭中：收藏只在这台手机上';
    final last = backup.lastSyncedAt?.toLocal();
    if (last == null) return '已开启，还没有传过';
    return '已开启 · 上次备份 ${_stamp(last)}';
  }

  String _backupSubtitle(PlaylistBackupState? backup) {
    if (backup == null) return '准备中…';
    if (!backup.enabled) return '关闭中：歌单只在这台手机上';
    final last = backup.lastSyncedAt?.toLocal();
    if (last == null) return '已开启，还没有传过';
    return '已开启 · 上次备份 ${_stamp(last)}';
  }

  String _mirrorSubtitle(PlaylistMirrorState? mirror) {
    if (mirror == null) return '准备中…';
    if (!mirror.enabled) return '关闭中：电脑上只看得到 music-dl 自己的歌单';
    if (mirror.lastSyncedAt == null) return '已开启，还没有同步过';
    final last = mirror.lastSyncedAt!.toLocal();
    return '已开启 · 上次同步 ${_stamp(last)} · ${mirror.mirroredCount} 张歌单';
  }

  String _stamp(DateTime value) {
    String two(int number) => number.toString().padLeft(2, '0');
    return '${value.month}-${two(value.day)} '
        '${two(value.hour)}:${two(value.minute)}';
  }
}

/// 身份缺少云备份能力时的提示卡。
class _NoticeCard extends StatelessWidget {
  const _NoticeCard({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline_rounded, size: 18, color: scheme.tertiary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: scheme.onSurface,
                fontSize: 12.5,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 顶部那张卡：一句话讲清「备份」和「同步」不是一回事。
class _DifferenceCard extends StatelessWidget {
  const _DifferenceCard();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '两件不同的事',
            style: TextStyle(
              color: scheme.outline,
              fontSize: 12,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(height: 12),
          _row(
            scheme,
            '备份',
            '换手机、重装 App 后把歌单捞回来。只存歌单清单，不含音频文件。',
          ),
          const SizedBox(height: 10),
          _row(
            scheme,
            '同步',
            '把歌单里能在线播放的歌放进 music-dl，电脑网页端「集合」能看到。',
          ),
        ],
      ),
    );
  }

  Widget _row(ColorScheme scheme, String label, String text) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 40,
          child: Text(
            label,
            style: TextStyle(
              color: scheme.primary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.4,
            ),
          ),
        ),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: scheme.onSurfaceVariant,
              fontSize: 13,
              height: 1.4,
            ),
          ),
        ),
      ],
    );
  }
}

/// 失败项：只显示第一句，点开看完整说明。
///
/// 服务端的 hint 有时三行，直接铺在列表里会把整张卡拉长，
/// 而且用户平时不需要看它，失败时才需要。
class _ProblemAction extends StatelessWidget {
  const _ProblemAction({
    super.key,
    required this.title,
    required this.detail,
  });

  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final firstLine = detail.split('\n').first;
    return SettingsAction(
      icon: Icons.error_outline_rounded,
      title: title,
      subtitle: firstLine,
      trailing: Icons.info_outline_rounded,
      onTap: () => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (sheetContext) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  title,
                  style: Theme.of(sheetContext).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                SelectableText(
                  detail,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                OutlinedButton(
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  child: const Text('知道了'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 等宽代码块 + 一键复制。
class _CodeBlock extends StatelessWidget {
  const _CodeBlock({required this.code, required this.label});

  final String code;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: scheme.outline,
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 8),
          SelectableText(
            code,
            style: TextStyle(
              fontFamily: 'Menlo',
              fontSize: 12,
              height: 1.55,
              color: scheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}
