import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/sync/playlist_backup_controller.dart';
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
    final errorMessage = backup?.errorMessage;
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
                          if (errorMessage != null)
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
                        '手机上自己导入的本地音乐不会跟着走，那部分本来就不在服务器上。',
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
