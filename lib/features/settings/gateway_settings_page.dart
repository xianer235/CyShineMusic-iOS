import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_config.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/ui/app_toast.dart';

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
  String? _probeError;

  /// 探测结果对应的明确指引，避免用户只看到一句英文。
  String? _probeHint;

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
  }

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
      _probeError = null;
      _probeHint = null;
    });

    try {
      final health = await probeGateway(draft);
      if (!mounted) return;
      setState(() {
        _health = health;
        _testing = false;
        _probeHint = _hintFor(health);
      });
    } on GatewayException catch (error) {
      if (!mounted) return;
      setState(() {
        _probeError = error.displayMessage;
        _probeHint = switch (error.kind) {
          GatewayErrorKind.unauthorized =>
            '令牌不对。到 NAS 的 compose 里核对 GATEWAY_TOKEN，注意别带空格。',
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
      if (!mounted) return;
      _urlController.text = normalized;
      setState(() => _saving = false);
      showAppToast(context, '已保存', type: AppToastType.success);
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
      _probeError = null;
      _probeHint = null;
    });
    showAppToast(context, '已清除网关配置');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final saved = ref.watch(gatewayConfigProvider).valueOrNull;
    final configured = saved?.isConfigured ?? false;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        Text(
          'NAS 音乐库和播放都经由这个网关。地址填网关本身，不是 music-dl；令牌就是 compose 里的 GATEWAY_TOKEN。',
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
            helperText: '不带 https:// 也可以，会自动补上',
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
            hintText: 'GATEWAY_TOKEN',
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
          _ResultCard(health: _health, error: _probeError, hint: _probeHint),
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
        ],
      ],
    );
  }
}

class _ResultCard extends StatelessWidget {
  const _ResultCard({
    required this.health,
    required this.error,
    required this.hint,
  });

  final GatewayHealth? health;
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
