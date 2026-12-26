import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_config.dart';
import '../../core/gateway/gateway_identity.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/ui/app_toast.dart';
import '../../core/ui/car_display_layout.dart';
import '../shell/shell_bottom_area.dart';

/// 「音乐库网关」设置页：填地址与令牌，测通再保存。
///
/// 测试连接用的是输入框里的值，而不只是已保存的值 —— 否则用户得先存一份
/// 错的配置才能试，改了设置立刻生效这一点也就没了。
class GatewaySettingsPage extends ConsumerStatefulWidget {
  const GatewaySettingsPage({super.key});

  @override
  ConsumerState<GatewaySettingsPage> createState() =>
      _GatewaySettingsPageState();
}

class _GatewaySettingsPageState extends ConsumerState<GatewaySettingsPage> {
  final _urlController = TextEditingController();
  final _tokenController = TextEditingController();

  bool _obscureToken = true;
  bool _testing = false;
  bool _saving = false;
  GatewayHealth? _health;
  GatewayIdentity? _probeIdentity;
  String? _probeError;

  /// 探测结果对应的明确指引，避免用户只看到一句英文。
  String? _probeHint;

  /// 「关于」区块的健康信息（版本 / 上游 / 登录态）。
  GatewayHealth? _about;
  bool _aboutLoading = false;
  String? _aboutError;

  /// 「解析自检」结果。
  GatewaySelfCheck? _selfCheck;
  bool _selfCheckRunning = false;
  String? _selfCheckError;

  @override
  void initState() {
    super.initState();
    _loadSaved();
  }

  @override
  void dispose() {
    _urlController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _loadSaved() async {
    final config = await ref.read(gatewayConfigProvider.future);
    if (!mounted) return;
    setState(() {
      _urlController.text = config.baseUrl;
      _tokenController.text = config.token;
    });
    if (config.isConfigured) unawaited(_loadAbout());
  }

  /// 读网关概况。失败只影响这一块，不打断设置本身。
  Future<void> _loadAbout() async {
    final client = ref.read(gatewayClientProvider);
    if (client == null || _aboutLoading) return;
    setState(() {
      _aboutLoading = true;
      _aboutError = null;
    });
    try {
      final health = await client.health();
      if (!mounted) return;
      setState(() {
        _about = health;
        _aboutLoading = false;
      });
    } on GatewayException catch (error) {
      if (!mounted) return;
      setState(() {
        _aboutError = error.displayMessage;
        _aboutLoading = false;
      });
    }
  }

  /// 跑解析自检。耗时可能到一分钟，期间按钮保持 loading。
  Future<void> _runSelfCheck() async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) {
      showAppToast(context, '先保存网关地址和令牌', type: AppToastType.warning);
      return;
    }
    setState(() {
      _selfCheckRunning = true;
      _selfCheckError = null;
    });
    try {
      final result = await client.selfcheck();
      if (!mounted) return;
      setState(() => _selfCheck = result);
    } on GatewayException catch (error) {
      if (!mounted) return;
      setState(() => _selfCheckError = error.displayMessage);
    } finally {
      if (mounted) setState(() => _selfCheckRunning = false);
    }
  }

  /// 用系统浏览器打开网关自带页面（`/player` 自检页、`/admin` 管理页）。
  Future<void> _openGatewayUrl(String path) async {
    final base = ref.read(gatewayConfigProvider).valueOrNull?.baseUrl ?? '';
    if (base.isEmpty) {
      showAppToast(context, '还没有保存网关地址', type: AppToastType.warning);
      return;
    }
    final uri = Uri.parse('$base$path');
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        showAppToast(context, '打不开浏览器，地址：$uri', type: AppToastType.error);
      }
    } on Object catch (error) {
      if (!mounted) return;
      showAppToast(context, '打开失败：$error', type: AppToastType.error);
    }
  }

  /// 网关自带的诊断页（`{baseUrl}/player`）。
  Future<void> _openGatewayPage() => _openGatewayUrl('/player');

  /// 网关管理页（`{baseUrl}/admin`）：添加游客、配置能力、重置令牌。
  Future<void> _openAdminPage() => _openGatewayUrl('/admin');

  GatewayConfig? _draftConfig() {
    final rawUrl = _urlController.text.trim();
    final token = _tokenController.text.trim();
    if (rawUrl.isEmpty || token.isEmpty) return null;
    try {
      return GatewayConfig(
        baseUrl: normalizeGatewayBaseUrl(rawUrl),
        token: token,
      );
    } on FormatException {
      return null;
    }
  }

  Future<void> _test() async {
    final draft = _draftConfig();
    if (draft == null) {
      showAppToast(context, '先填好网关地址和令牌', type: AppToastType.warning);
      return;
    }

    setState(() {
      _testing = true;
      _health = null;
      _probeIdentity = null;
      _probeError = null;
      _probeHint = null;
    });

    try {
      final health = await probeGateway(draft);
      final identity = await probeGatewayIdentity(draft);
      if (!mounted) return;
      setState(() {
        _health = health;
        _probeIdentity = identity;
        _testing = false;
        _probeHint = _hintFor(health);
      });
    } on GatewayException catch (error) {
      if (!mounted) return;
      setState(() {
        _probeError = error.displayMessage;
        _probeHint = switch (error.kind) {
          GatewayErrorKind.unauthorized =>
            '令牌不对。核对是否填错，或请主人在网关管理页 /admin 重置；主人令牌就是 compose 里的 GATEWAY_TOKEN，注意别带空格。',
          GatewayErrorKind.notFound =>
            '网址指到了别的服务，或者网关镜像太旧。先确认地址填的是网关（不是 music-dl）。',
          GatewayErrorKind.network => '连不上。检查域名是否解析、隧道是否在线，以及手机当前网络。',
          _ => null,
        };
        _testing = false;
      });
    }
  }

  String? _hintFor(GatewayHealth health) {
    if (!health.upstreamReachable) {
      return '网关通了，但连不上 music-dl。检查两者是否在同一个 compose 网络里。';
    }
    if (!health.authValid) {
      return 'music-dl 登录失败。多半是网关里填的管理员账号或密码不对。';
    }
    return null;
  }

  Future<void> _save() async {
    final rawUrl = _urlController.text.trim();
    final token = _tokenController.text.trim();
    if (rawUrl.isEmpty || token.isEmpty) {
      showAppToast(context, '地址和令牌都要填', type: AppToastType.warning);
      return;
    }

    final String normalized;
    try {
      normalized = normalizeGatewayBaseUrl(rawUrl);
    } on FormatException catch (error) {
      showAppToast(context, error.message, type: AppToastType.error);
      return;
    }

    setState(() => _saving = true);
    try {
      await ref
          .read(gatewayConfigProvider.notifier)
          .save(GatewayConfig(baseUrl: normalized, token: token));
      // 换了地址/令牌，重新认一次身份（游客 / 主人 / 各项能力）。
      ref.invalidate(gatewayIdentityProvider);
      GatewayIdentity? identity;
      try {
        identity = await ref.read(gatewayIdentityProvider.future);
      } catch (_) {
        identity = null;
      }
      if (!mounted) return;
      _urlController.text = normalized;
      setState(() {
        _saving = false;
        // 换了地址/令牌，旧的健康信息和自检结果都不再可信。
        _about = null;
        _aboutError = null;
        _selfCheck = null;
        _selfCheckError = null;
      });
      showAppToast(
        context,
        identity == null ? '已保存' : '已连接，身份：${identity.displayLabel}',
        type: AppToastType.success,
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      showAppToast(context, '保存失败：$error', type: AppToastType.error);
    }
  }

  Future<void> _clear() async {
    await ref.read(gatewayConfigProvider.notifier).clear();
    if (!mounted) return;
    setState(() {
      _urlController.clear();
      _tokenController.clear();
      _health = null;
      _probeIdentity = null;
      _probeError = null;
      _probeHint = null;
      _about = null;
      _aboutError = null;
      _selfCheck = null;
      _selfCheckError = null;
    });
    showAppToast(context, '已清除网关配置');
  }

  @override
  Widget build(BuildContext context) {
    // 配置存好之后 gatewayClientProvider 才会出现；据此补拉一次概况，
    // 免得上一次调用因为 client 还是 null 而一直空着。
    ref.listen<GatewayClient?>(gatewayClientProvider, (previous, next) {
      if (next == null || identical(previous, next)) return;
      // 地址或令牌变了，旧的概况立刻作废，按新客户端重读一次。
      if (mounted) {
        setState(() {
          _about = null;
          _aboutError = null;
        });
      }
      unawaited(_loadAbout());
    });

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final saved = ref.watch(gatewayConfigProvider).valueOrNull;
    final configured = saved?.isConfigured ?? false;
    final identity = ref.watch(gatewayIdentityProvider).valueOrNull;
    // 老网关没有 /api/me（identity 为 null）时保留解析自检入口。
    final canSelfCheck = identity == null || identity.canOps;

    // 和其他设置子页一致：iPad / 车机宽屏下居中限宽 640，输入框不被拉满全屏。
    final content = ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        12,
        16,
        ShellBottomArea.contentPadding(context, 32),
      ),
      children: [
        Text(
          '服务器库和播放都经由这个网关。地址填网关本身，不是 music-dl；令牌由服务器主人提供（主人自己的令牌就是 compose 里的 GATEWAY_TOKEN）。',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
            height: 1.55,
          ),
        ),
        const SizedBox(height: 18),
        TextField(
          controller: _urlController,
          keyboardType: TextInputType.url,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: '网关地址',
            hintText: 'https://mapi.example.com',
            helperText: '不带 http:// 也可以：IP 或带端口自动按 http，域名按 https',
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _tokenController,
          obscureText: _obscureToken,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: '访问令牌',
            hintText: '主人令牌或主人分给你的游客令牌',
            suffixIcon: IconButton(
              tooltip: _obscureToken ? '显示' : '隐藏',
              onPressed: () => setState(() => _obscureToken = !_obscureToken),
              icon: Icon(
                _obscureToken
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
              ),
            ),
          ),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _testing ? null : _test,
                icon: _testing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.wifi_tethering_rounded, size: 18),
                label: Text(_testing ? '测试中…' : '测试连接'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: const Icon(Icons.check_rounded, size: 18),
                label: const Text('保存'),
              ),
            ),
          ],
        ),
        if (_health != null || _probeError != null) ...[
          const SizedBox(height: 18),
          _ResultCard(
            health: _health,
            identity: _probeIdentity,
            error: _probeError,
            hint: _probeHint,
          ),
        ],
        if (configured) ...[
          const SizedBox(height: 20),
          Row(
            children: [
              Icon(
                Icons.link_rounded,
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '已保存：${saved!.baseUrl}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(onPressed: _clear, child: const Text('清除')),
            ],
          ),
          if (identity != null) ...[
            const SizedBox(height: 18),
            _IdentityCard(
              identity: identity,
              baseUrl: saved.baseUrl,
              theme: theme,
              onOpenAdmin: identity.isOwner ? _openAdminPage : null,
            ),
          ],
          if (canSelfCheck) ...[
            const SizedBox(height: 26),
            _SectionHeader(title: '解析自检', theme: theme),
            const SizedBox(height: 8),
            _SelfCheckCard(
              running: _selfCheckRunning,
              result: _selfCheck,
              error: _selfCheckError,
              onRun: _runSelfCheck,
            ),
          ],
          const SizedBox(height: 26),
          _SectionHeader(title: '关于', theme: theme),
          const SizedBox(height: 8),
          _AboutCard(
            baseUrl: saved.baseUrl,
            health: _about,
            loading: _aboutLoading,
            error: _aboutError,
            onReload: _loadAbout,
            onOpenPage: _openGatewayPage,
          ),
        ],
      ],
    );
    return Center(
      child: ConstrainedBox(
        constraints: CarDisplayLayout.contentConstraints(
          context,
          maxWidth: 640,
        ),
        child: content,
      ),
    );
  }
}

/// 身份卡：一眼看出当前令牌是主人还是游客、能用什么。
///
/// 游客默认只能听歌、下载到手机和云备份自己的歌单收藏，不能把歌曲存到
/// 服务器库。把这些写在设置页最显眼处，比等用户点了存库才报 403 好得多。
class _IdentityCard extends StatelessWidget {
  const _IdentityCard({
    required this.identity,
    required this.baseUrl,
    required this.theme,
    this.onOpenAdmin,
  });

  final GatewayIdentity identity;
  final String baseUrl;
  final ThemeData theme;

  /// 只有主人有管理页入口；游客拿游客令牌打开 `/admin` 也做不了操作。
  final VoidCallback? onOpenAdmin;

  @override
  Widget build(BuildContext context) {
    final scheme = theme.colorScheme;
    final guest = !identity.isOwner;
    final tone = identity.serverReadOnly ? scheme.tertiary : scheme.primary;
    return Container(
      key: const ValueKey('gateway-identity-card'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tone.withValues(alpha: 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                guest
                    ? Icons.person_outline_rounded
                    : Icons.verified_user_outlined,
                size: 20,
                color: tone,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '已连接 · ${identity.displayLabel}',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              if (identity.serverReadOnly)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: tone.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '服务器只读模式',
                    style: theme.textTheme.labelSmall?.copyWith(color: tone),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            identity.summary,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            guest
                ? '令牌由主人在网关管理页生成；权限调整后这里会自动更新。'
                : '浏览器打开 $baseUrl/admin 可添加游客、配置每人的权限。',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.45,
            ),
          ),
          if (onOpenAdmin != null) ...[
            const SizedBox(height: 2),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('gateway-open-admin'),
                onPressed: onOpenAdmin,
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: const Text('打开管理页'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, required this.theme});

  final String title;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Text(
      title,
      style: theme.textTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w600,
        color: theme.colorScheme.onSurface,
      ),
    );
  }
}

/// 解析自检结果。
///
/// 失败项单独标红并给出"下一步"：`structure` 失败只能更新网关镜像，
/// `request` 失败先查 NAS 上的 music-dl 是否在跑 —— 两种情况用户能做的事
/// 完全不同，用同一句话糊过去只会浪费时间。
class _SelfCheckCard extends StatelessWidget {
  const _SelfCheckCard({
    required this.running,
    required this.result,
    required this.error,
    required this.onRun,
  });

  final bool running;
  final GatewaySelfCheck? result;
  final String? error;
  final Future<void> Function() onRun;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final check = result;
    final failed = check == null ? 0 : check.total - check.passed;
    final tone = error != null || failed > 0 ? scheme.error : scheme.primary;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                check == null
                    ? Icons.fact_check_outlined
                    : (failed == 0
                          ? Icons.verified_outlined
                          : Icons.report_gmailerrorred_outlined),
                size: 20,
                color: check == null ? scheme.onSurfaceVariant : tone,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  check == null
                      ? '检查网关能不能正常解析上游页面'
                      : (failed == 0
                            ? '全部通过（${check.passed}/${check.total}）'
                            : '${check.passed}/${check.total} 通过'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              TextButton(
                onPressed: running ? null : () => onRun(),
                child: Text(
                  running ? '检测中…' : (check == null ? '开始检测' : '重新检测'),
                ),
              ),
            ],
          ),
          if (running) ...[
            const SizedBox(height: 6),
            const LinearProgressIndicator(minHeight: 3),
            const SizedBox(height: 6),
            Text(
              '要串行跑搜索、榜单、本地库三项，最长约一分钟。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          if (error != null) ...[
            const SizedBox(height: 8),
            Text(
              error!,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
            const SizedBox(height: 4),
            Text(
              '没拿到自检结果：先确认网关地址能打开，再点「重新检测」。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.4,
              ),
            ),
          ],
          if (check != null) ...[
            for (final item in check.results) ...[
              const SizedBox(height: 8),
              _SelfCheckRow(item: item, theme: theme),
            ],
            if (failed > 0) ...[
              const SizedBox(height: 10),
              Text(
                check.hasStructureFailure
                    ? '上游页面结构可能变了，需要更新网关镜像。'
                    : '网关连不上 music-dl，先确认服务器上 music-dl 正在运行、登录态有效。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.error,
                  height: 1.45,
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _SelfCheckRow extends StatelessWidget {
  const _SelfCheckRow({required this.item, required this.theme});

  final GatewaySelfCheckItem item;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    final scheme = theme.colorScheme;
    final color = item.pass ? scheme.primary : scheme.error;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          item.pass ? Icons.check_circle_outline_rounded : Icons.error_outline,
          size: 16,
          color: color,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${item.name.isEmpty ? '未命名项' : item.name} · ${item.pass ? '通过' : '失败'}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w500,
                ),
              ),
              if (item.detail.isNotEmpty)
                Text(
                  item.detail,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 「关于」：网关版本 / 上游可达 / 登录态，以及跳转到网关自带诊断页。
class _AboutCard extends StatelessWidget {
  const _AboutCard({
    required this.baseUrl,
    required this.health,
    required this.loading,
    required this.error,
    required this.onReload,
    required this.onOpenPage,
  });

  final String baseUrl;
  final GatewayHealth? health;
  final bool loading;
  final String? error;
  final Future<void> Function() onReload;
  final Future<void> Function() onOpenPage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final info = health;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _row(
            theme,
            '网关版本',
            info == null ? '未知' : (info.version.isEmpty ? '未知' : info.version),
          ),
          _row(
            theme,
            '上游 music-dl',
            info == null
                ? '未知'
                : (info.upstreamReachable
                      ? '可达${info.latencyMs == null ? '' : '（${info.latencyMs} ms）'}'
                      : '不可达'),
          ),
          _row(
            theme,
            '登录态',
            info == null ? '未知' : (info.authValid ? '已登录' : '未登录'),
          ),
          // 备份存不进去时，用户最先来这里看：网关是不是没配目录。
          // 「网关版本偏旧」是 < v0.6.4 的情况，那段 storage 是后加的。
          _row(
            theme,
            '备份存储',
            info == null
                ? '未知'
                : (info.storage?.summary ?? '网关版本偏旧'),
          ),
          if (info?.upstreamReason != null && info!.upstreamReason!.isNotEmpty)
            _row(theme, '原因', info.upstreamReason!),
          if (info?.authLastError != null && info!.authLastError!.isNotEmpty)
            _row(theme, '登录错误', info.authLastError!),
          if (error != null) ...[
            const SizedBox(height: 6),
            Text(
              error!,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ],
          const SizedBox(height: 4),
          Row(
            children: [
              TextButton.icon(
                onPressed: loading ? null : () => onReload(),
                icon: loading
                    ? const SizedBox.square(
                        dimension: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 17),
                label: Text(loading ? '读取中…' : '刷新概况'),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: baseUrl.isEmpty ? null : () => onOpenPage(),
                icon: const Icon(Icons.open_in_new_rounded, size: 17),
                label: const Text('打开网关自检页'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _row(ThemeData theme, String label, String value) {
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 104,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(child: Text(value, style: theme.textTheme.bodySmall)),
        ],
      ),
    );
  }
}

class _ResultCard extends StatelessWidget {
  const _ResultCard({
    required this.health,
    required this.error,
    required this.hint,
    this.identity,
  });

  final GatewayHealth? health;
  final GatewayIdentity? identity;
  final String? error;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final ok = health?.isHealthy ?? false;
    final tone = error != null
        ? scheme.error
        : (ok ? scheme.primary : scheme.tertiary);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tone.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                error != null
                    ? Icons.error_outline_rounded
                    : (ok
                          ? Icons.check_circle_outline_rounded
                          : Icons.warning_amber_rounded),
                size: 20,
                color: tone,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  error != null ? '连接失败' : (ok ? '连接正常' : '网关在线，但上游不可用'),
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: tone,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (error != null) ...[
            const SizedBox(height: 8),
            Text(error!, style: theme.textTheme.bodySmall),
          ],
          if (identity != null) ...[
            const SizedBox(height: 10),
            _row(theme, '身份', identity!.displayLabel),
            _row(theme, '权限', identity!.summary),
          ],
          if (health != null) ...[
            const SizedBox(height: 10),
            _row(
              theme,
              '网关版本',
              health!.version.isEmpty ? '未知' : health!.version,
            ),
            _row(
              theme,
              'music-dl',
              health!.upstreamReachable
                  ? '可达${health!.latencyMs == null ? '' : '（${health!.latencyMs} ms）'}'
                  : '不可达',
            ),
            _row(theme, '登录态', health!.authValid ? '已登录' : '未登录'),
            if (health!.upstreamReason != null)
              _row(theme, '原因', health!.upstreamReason!),
            if (health!.authLastError != null)
              _row(theme, '登录错误', health!.authLastError!),
          ],
          if (hint != null) ...[
            const SizedBox(height: 10),
            Text(
              hint!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.5,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _row(ThemeData theme, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 76,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(child: Text(value, style: theme.textTheme.bodySmall)),
        ],
      ),
    );
  }
}
