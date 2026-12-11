import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/models/enums.dart';
import '../../core/storage/settings_store.dart';
import '../../core/ui/app_toast.dart';
import '../../core/ui/car_display_layout.dart';
import '../discovery/discovery_controller.dart';
import '../shell/shell_bottom_area.dart';
import '../shell/shell_toolbar_visibility.dart';
import 'widgets/discovery_source_order_sheet.dart';
import 'widgets/settings_action.dart';
import 'widgets/settings_menu.dart';

/// 设置 → 高级。
///
/// 主设置页只放「日常会改的」：主题、播放、下载、同步、关于。
/// 这里收的是改完就很少再动、或者只有排查时才用的开关：
/// 音源脚本的文件选择方式、搜索源开关、发现页平台顺序、调试日志。
///
/// 不合并进主页面不是嫌它长，是这些项一旦摆在主题和音质旁边，
/// 会让人以为「搜索源管理」和「夜间模式」是一个量级的设置。
class AdvancedSettingsPage extends ConsumerWidget {
  const AdvancedSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final gatewayConfigured = ref.watch(gatewayClientProvider) != null;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      body: CustomScrollView(
        key: const PageStorageKey('advanced-settings-scroll'),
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
                        title: '音源',
                        children: [
                          if (!gatewayConfigured)
                            SettingsSwitchAction(
                              key: const ValueKey(
                                'source-file-picker-setting',
                              ),
                              icon: Icons.snippet_folder_outlined,
                              title: '音源内置文件选择器',
                              subtitle: '系统无法选择 JS 时开启，支持内部存储和 U 盘',
                              value: settings.useBuiltInSourceFilePicker,
                              onChanged: (value) => ref
                                  .read(settingsProvider.notifier)
                                  .setUseBuiltInSourceFilePicker(value),
                            ),
                          SettingsMenuAction(
                            key: const ValueKey('search-source-menu'),
                            menuId: 'search-source-menu',
                            icon: Icons.manage_search_rounded,
                            title: '搜索源管理',
                            subtitle: gatewayConfigured
                                ? '让网关去抓：${settings.enabledSearchSources.map((source) => source.label).join('、')}'
                                : '已启用 ${settings.enabledSearchSources.map((source) => source.label).join('、')}',
                            multiSelect: true,
                            options: [
                              for (final source in kManageableSearchSources)
                                SettingsMenuOption(
                                  id: source.code,
                                  label: source.label,
                                  selected: settings.enabledSearchSources
                                      .contains(source),
                                  enabled:
                                      settings.enabledSearchSources.length !=
                                          1 ||
                                      !settings.enabledSearchSources.contains(
                                        source,
                                      ),
                                  onSelected: () => _setSearchSourceEnabled(
                                    context,
                                    ref,
                                    source,
                                    !settings.enabledSearchSources.contains(
                                      source,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          SettingsAction(
                            key: const ValueKey('discovery-source-order'),
                            icon: Icons.explore_outlined,
                            title: '发现页平台顺序',
                            subtitle: settings.discoverySourceOrder
                                .map((source) => source.label)
                                .join('、'),
                            trailing: Icons.chevron_right_rounded,
                            onTap: () => unawaited(
                              _showDiscoverySourceOrderSheet(context, ref),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      SettingsCard(
                        title: '排查',
                        children: [
                          DebugModeRow(
                            value: settings.debugMode,
                            onChanged: (value) => ref
                                .read(settingsProvider.notifier)
                                .setDebugMode(value),
                          ),
                          if (settings.debugMode) ...[
                            const SizedBox(height: 12),
                            SettingsAction(
                              key: const ValueKey('debug-console-setting'),
                              icon: Icons.terminal_rounded,
                              title: '日志控制台',
                              subtitle: '实时查看播放、缓冲、音源和网络错误',
                              trailing: Symbols.chevron_right,
                              onTap: () => context.go('/debug'),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        '这些开关改完一般不用再回来。搜索源只影响搜歌时问哪几个平台，'
                        '平台顺序只影响发现页的排列。',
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

  Future<void> _showDiscoverySourceOrderSheet(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final toolbar = ref.read(shellToolbarVisibleProvider.notifier);
    final wasToolbarVisible = ref.read(shellToolbarVisibleProvider);
    toolbar.state = false;
    try {
      await showDiscoverySourceOrderSheet(
        context,
        order: ref.read(settingsProvider).discoverySourceOrder,
        onChanged: (order) async {
          await ref
              .read(settingsProvider.notifier)
              .setDiscoverySourceOrder(order);
          ref.read(selectedDiscoverySourceProvider.notifier).state = order.first;
        },
      );
    } finally {
      if (toolbar.mounted) toolbar.state = wasToolbarVisible;
    }
  }

  Future<void> _setSearchSourceEnabled(
    BuildContext context,
    WidgetRef ref,
    MusicSource source,
    bool enabled,
  ) async {
    final changed = await ref
        .read(settingsProvider.notifier)
        .setSearchSourceEnabled(source, enabled);
    if (!changed && context.mounted) {
      showAppToast(context, '至少保留一个搜索源', type: AppToastType.warning);
    }
  }
}
