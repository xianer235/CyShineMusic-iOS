import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/sync/playlist_backup_controller.dart';
import '../../core/sync/playlist_mirror_controller.dart';
import '../../core/ui/app_toast.dart';
import '../../core/ui/car_display_layout.dart';
import '../shell/shell_bottom_area.dart';
import 'widgets/settings_action.dart';

/// 设置 → 其他 → 歌单备份到服务器。
///
/// 这里只解释「备份是什么、现在什么状态、要不要手动补一次」，
/// 不做导入导出：歌单本来就在本地，备份的作用是换个设备还能找回来。
class PlaylistBackupPage extends ConsumerStatefulWidget {
  const PlaylistBackupPage({super.key});

  @override
  ConsumerState<PlaylistBackupPage> createState() => _PlaylistBackupPageState();
}

class _PlaylistBackupPageState extends ConsumerState<PlaylistBackupPage> {
  bool _manualBusy = false;
  bool _mirrorBusy = false;

  Future<void> _mirrorNow() async {
    if (_mirrorBusy) return;
    setState(() => _mirrorBusy = true);
    try {
      await ref
          .read(playlistMirrorControllerProvider.notifier)
          .syncNow(silent: false);
      if (!mounted) return;
      showAppToast(context, '在线曲目已同步到 music-dl', type: AppToastType.success);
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
    } on GatewayException catch (error) {
      if (!mounted) return;
      showAppToast(context, error.displayMessage, type: AppToastType.error);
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
    final errorMessage = _friendlyError(backup?.errorMessage);
    final mirror = ref.watch(playlistMirrorControllerProvider).valueOrNull;
    final gatewayReady = ref.watch(gatewayClientProvider) != null;
    final busy = _manualBusy || (backup?.busy ?? false);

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
                      SettingsCard(
                        title: '自动备份',
                        children: [
                          SettingsSwitchAction(
                            key: const ValueKey('playlist-backup-toggle'),
                            icon: Icons.backup_outlined,
                            title: '歌单备份到服务器',
                            subtitle: gatewayReady
                                ? (_autoSubtitle(backup) ?? '改完歌单几秒后自动上传一份')
                                : '先在「音乐网关」里填好地址和令牌',
                            value: backup?.enabled ?? false,
                            onChanged: (next) {
                              if (next && !gatewayReady) {
                                showAppToast(
                                  context,
                                  '先在「音乐网关」里填好地址和令牌',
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
                        ],
                      ),
                      const SizedBox(height: 16),
                      SettingsCard(
                        title: '同步到 music-dl',
                        children: [
                          SettingsSwitchAction(
                            key: const ValueKey('playlist-mirror-toggle'),
                            icon: Icons.cloud_sync_outlined,
                            title: '在线曲目同步到电脑端',
                            subtitle: !gatewayReady
                                ? '先在「音乐网关」里填好地址和令牌'
                                : mirror?.needsGatewayUpgrade == true
                                ? '网关镜像过旧，请升级到支持歌单写入的版本'
                                : _mirrorSubtitle(mirror),
                            value: mirror?.enabled ?? false,
                            onChanged: (next) {
                              if (next && !gatewayReady) {
                                showAppToast(
                                  context,
                                  '先在「音乐网关」里填好地址和令牌',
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
                                : '立即同步一次',
                            subtitle: '只同步有在线音源的歌；本地导入和离线副本仍在手机',
                            trailing: Symbols.sync,
                            onTap: () {
                              if (_mirrorBusy || mirror?.busy == true) return;
                              if (!gatewayReady || mirror?.enabled != true) {
                                showAppToast(
                                  context,
                                  !gatewayReady
                                      ? '先在「音乐网关」里填好地址和令牌'
                                      : '先打开「在线曲目同步到电脑端」',
                                  type: AppToastType.error,
                                );
                                return;
                              }
                              _mirrorNow();
                            },
                          ),
                          if (mirror?.errorMessage != null)
                            SettingsAction(
                              key: const ValueKey('playlist-mirror-error'),
                              icon: Icons.error_outline_rounded,
                              title: '上次同步没成功',
                              subtitle: _friendlyError(mirror?.errorMessage),
                              trailing: Icons.info_outline_rounded,
                              onTap: () => showAppToast(
                                context,
                                _friendlyError(mirror?.errorMessage),
                                type: AppToastType.error,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      SettingsCard(
                        title: '现在',
                        children: [
                          SettingsAction(
                            key: const ValueKey('playlist-backup-sync-now'),
                            icon: Icons.sync_rounded,
                            title: busy ? '正在备份…' : '立即备份一次',
                            subtitle:
                                '把手机上的歌单和服务器上的合并后各存一份；'
                                '两边都有的歌单按更新时间取新的',
                            trailing: Symbols.sync,
                            onTap: () {
                              if (busy) return;
                              if (!gatewayReady) {
                                showAppToast(
                                  context,
                                  '先在「音乐网关」里填好地址和令牌',
                                  type: AppToastType.error,
                                );
                                return;
                              }
                              _syncNow();
                            },
                          ),
                          if (errorMessage.isNotEmpty)
                            SettingsAction(
                              key: const ValueKey('playlist-backup-error'),
                              icon: Icons.error_outline_rounded,
                              title: '上次备份没成功',
                              subtitle: errorMessage,
                              trailing: Icons.info_outline_rounded,
                              onTap: () => showAppToast(
                                context,
                                errorMessage,
                                type: AppToastType.error,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        '歌单里存的是「哪首歌、来自哪个源」，不含音频文件，'
                        '整份备份通常只有几十 KB。手机丢了、换新机、重装 App，'
                        '在新手机上打开这个开关，歌单会自己回来；'
                        '手机上自己导入的本地音乐不会跟着走，那部分本来就不在服务器上。\n\n'
                        '「同步到 music-dl」是另一回事：它把歌单里有在线来源的歌'
                        '写进 music-dl，电脑网页端按「集合」就能看到；'
                        '本地导入和离线副本没有在线来源，只留在手机。'
                        '它按「新建 / 改名 / 加歌 / 删歌」增量写入，'
                        '同名歌单会续用，不会每同步一次就多一张。',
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

  /// 把服务端的错误翻译成「下一步该在哪改」。
  ///
  /// 「服务器没有开启数据目录」是网关侧没配 `GATEWAY_DATA_DIR` 时的原文，
  /// 用户看不出这是要改 compose，只会以为歌单同步坏了。
  String _friendlyError(String? raw) {
    final text = raw ?? '';
    if (text.contains('数据目录') || text.contains('storage_unavailable')) {
      return '网关没开数据目录。在 NAS 的 compose 里给 gateway 服务加 '
          'GATEWAY_DATA_DIR: /data 和 volumes 里的 gateway-state:/data，'
          '再 docker compose up -d。\n'
          '只想让电脑端看到歌单的话，用下面「同步到 music-dl」，'
          '那条路不依赖数据目录。';
    }
    return text;
  }

  String _mirrorSubtitle(PlaylistMirrorState? mirror) {
    if (mirror == null) return '准备中…';
    if (!mirror.enabled) return '关闭后只在手机上用这些歌单';
    if (mirror.lastSyncedAt == null) return '已开启，还没有同步过';
    final last = mirror.lastSyncedAt!.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '已开启 · 上次同步 ${last.month}-${two(last.day)} '
        '${two(last.hour)}:${two(last.minute)} · ${mirror.mirroredCount} 张在线歌单';
  }

  String? _autoSubtitle(PlaylistBackupState? backup) {
    if (backup == null) return null;
    if (!backup.enabled) return '关闭后歌单只存在这台手机上';
    final last = backup.lastSyncedAt?.toLocal();
    if (last == null) return '已开启，还没有传过';
    String two(int value) => value.toString().padLeft(2, '0');
    return '已开启 · 上次备份 '
        '${last.month}-${two(last.day)} ${two(last.hour)}:${two(last.minute)}';
  }
}
