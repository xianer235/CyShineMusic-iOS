import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/playlists/playlist_models.dart';
import '../../features/playlists/playlist_store.dart';
import '../gateway/gateway_client.dart';
import '../gateway/gateway_identity.dart';
import '../gateway/gateway_models.dart';
import '../storage/settings_store.dart';
import 'playlist_backup_merge.dart';
import 'playlist_mirror_controller.dart';

/// 歌单在服务器上的一份备份。
///
/// 为什么要有它（WebDAV 同步已经在跑了）：WebDAV 得先有一台开好 WebDAV 的
/// 机器、再填地址账号密码；网关地址和令牌本来就已经填在设置里了，顺手就能
/// 存一份。手机丢了、换机、重装，歌单都还在。
///
/// 三条原则：
///   - **本地是真相**：断网照常用，联网了再补传，界面上不出现"等待同步"的锁；
///   - **逐条合并**：两台设备各自的改都留下，不做整份覆盖（见 merge 文件）；
///   - **删除有墓碑**：不然对端会把删掉的歌单又送回来。
const String playlistBackupName = 'playlists';

const String _prefsEnabled = 'playlist_backup_enabled_v1';
const String _prefsLastSyncAt = 'playlist_backup_last_sync_at_v1';
const String _prefsTombstones = 'playlist_backup_tombstones_v1';

/// 改完歌单别立刻上传：批量下载、整单导入会连着改十几次，
/// 每次都传一遍既费流量又没意义。
const Duration _uploadDebounce = Duration(seconds: 4);

enum PlaylistBackupPhase { disabled, idle, syncing, failure }

class PlaylistBackupState {
  const PlaylistBackupState({
    required this.enabled,
    required this.phase,
    this.lastSyncedAt,
    this.errorMessage,
  });

  final bool enabled;
  final PlaylistBackupPhase phase;
  final DateTime? lastSyncedAt;
  final String? errorMessage;

  bool get busy => phase == PlaylistBackupPhase.syncing;

  PlaylistBackupState copyWith({
    bool? enabled,
    PlaylistBackupPhase? phase,
    DateTime? lastSyncedAt,
    String? errorMessage,
    bool clearError = false,
  }) {
    return PlaylistBackupState(
      enabled: enabled ?? this.enabled,
      phase: phase ?? this.phase,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class PlaylistBackupController extends AsyncNotifier<PlaylistBackupState> {
  late SharedPreferences _preferences;
  Timer? _timer;
  bool _ready = false;
  bool _busy = false;
  bool _applying = false;
  List<String> _knownIds = const [];
  Map<String, DateTime> _tombstones = const {};

  @override
  Future<PlaylistBackupState> build() async {
    _preferences = ref.read(sharedPreferencesProvider);
    _tombstones = _decodeTombstones(_preferences.getString(_prefsTombstones));
    _knownIds = [for (final playlist in ref.read(localPlaylistsProvider)) playlist.id];
    ref.onDispose(() => _timer?.cancel());
    ref.listen<List<LocalPlaylist>>(localPlaylistsProvider, (_, next) {
      _onLocalChange(next);
    });

    final enabled = _preferences.getBool(_prefsEnabled) ?? true;
    final lastSyncedAt = DateTime.tryParse(
      _preferences.getString(_prefsLastSyncAt) ?? '',
    );
    Timer.run(() => unawaited(_initialize()));
    return PlaylistBackupState(
      enabled: enabled,
      phase: enabled ? PlaylistBackupPhase.idle : PlaylistBackupPhase.disabled,
      lastSyncedAt: lastSyncedAt,
    );
  }

  /// 当前身份有没有云备份能力；身份未知（老网关 / 读取中）按有权限处理。
  bool get _canBackup {
    final identity = ref.read(gatewayIdentityProvider).valueOrNull;
    return identity == null || identity.has(GatewayCapability.backup);
  }

  Future<void> _initialize() async {
    _ready = true;
    final current = state.valueOrNull;
    if (current == null || !current.enabled) return;
    if (ref.read(gatewayClientProvider) == null) return;
    if (!_canBackup) return;
    await _sync(silent: true);
  }

  Future<void> setEnabled(bool value) async {
    await _preferences.setBool(_prefsEnabled, value);
    final current = state.valueOrNull ?? await future;
    state = AsyncData(
      current.copyWith(
        enabled: value,
        phase: value ? PlaylistBackupPhase.idle : PlaylistBackupPhase.disabled,
        clearError: true,
      ),
    );
    if (value) {
      await _sync(silent: true);
    } else {
      _timer?.cancel();
    }
  }

  /// 手动同步：失败会抛出去，页面据此提示。
  Future<void> syncNow() => _sync(silent: false);

  /// 回到前台补一次：手机上经常是「放着没网、切回来才有网」。
  Future<void> onAppResumed() async {
    final current = state.valueOrNull;
    if (current?.enabled != true || current!.busy) return;
    if (!_canBackup) return;
    await _sync(silent: true);
  }

  void _onLocalChange(List<LocalPlaylist> next) {
    final ids = [for (final playlist in next) playlist.id];
    final removed = _knownIds.where((id) => !ids.contains(id)).toList();
    _knownIds = ids;
    if (removed.isNotEmpty) {
      final now = DateTime.now().toUtc();
      _tombstones = {
        ..._tombstones,
        for (final id in removed) id: now,
      };
      unawaited(_persistTombstones());
    }
    // 合并写回本地也会触发这里，别再弹一次上传。
    if (_applying || !_ready) return;
    if (!_canBackup) return;
    _scheduleUpload();
  }

  void _scheduleUpload() {
    _timer?.cancel();
    _timer = Timer(_uploadDebounce, () => unawaited(_sync(silent: true)));
  }

  PlaylistBackupPayload _localPayload() {
    return PlaylistBackupPayload(
      playlists: List<LocalPlaylist>.unmodifiable(
        ref.read(localPlaylistsProvider),
      ),
      deleted: _tombstones,
    );
  }

  Future<void> _sync({required bool silent}) async {
    if (_busy) return;
    final current = state.valueOrNull;
    if (current == null || !current.enabled) return;
    if (!_canBackup) {
      if (!silent) {
        throw const GatewayException(
          GatewayErrorKind.forbiddenCapability,
          '当前身份没有云备份权限，请让主人在管理页打开',
        );
      }
      return;
    }
    final client = ref.read(gatewayClientProvider);
    if (client == null) {
      if (!silent) {
        throw const GatewayException(
          GatewayErrorKind.notConfigured,
          '还没填网关地址和令牌，先在「音乐网关」里配置',
        );
      }
      return;
    }

    _busy = true;
    _timer?.cancel();
    state = AsyncData(
      (state.valueOrNull ?? current).copyWith(
        phase: PlaylistBackupPhase.syncing,
        clearError: true,
      ),
    );

    try {
      var record = await client.readAppState(playlistBackupName);
      var remote = PlaylistBackupPayload.tryDecode(record.data);
      var merge = mergePlaylistBackup(local: _localPayload(), remote: remote);

      if (merge.writeLocal) {
        await _applyLocally(merge);
      }
      _tombstones = merge.deleted;
      await _persistTombstones();

      if (merge.push) {
        final written = await _push(client, baseRev: record.rev, merge: merge);
        if (written == null) {
          // 撞了冲突：对端在这几秒里也改了。重新读、重新合、再推一次。
          final latest = await client.readAppState(playlistBackupName);
          remote = PlaylistBackupPayload.tryDecode(latest.data);
          merge = mergePlaylistBackup(
            local: _localPayload(),
            remote: remote,
          );
          if (merge.writeLocal) await _applyLocally(merge);
          _tombstones = merge.deleted;
          await _persistTombstones();
          // 再撞就放着，等下一次改动或回到前台时再试 —— 本地数据已经是对的，
          // 别因为两台设备同时操作就弹一个吓人的错误。
          await _push(client, baseRev: latest.rev, merge: merge);
        }
      }

      final now = DateTime.now();
      await _preferences.setString(_prefsLastSyncAt, now.toUtc().toIso8601String());
      state = AsyncData(
        (state.valueOrNull ?? current).copyWith(
          phase: PlaylistBackupPhase.idle,
          lastSyncedAt: now,
          clearError: true,
        ),
      );
      // 备份成功后顺手做镜像：备份把歌单合并好了，这时拿到的才是最新那份。
      // 镜像失败不影响备份状态，它有自己独立的提示。
      unawaited(ref.read(playlistMirrorControllerProvider.notifier).syncNow());
    } catch (error) {
      state = AsyncData(
        (state.valueOrNull ?? current).copyWith(
          phase: PlaylistBackupPhase.failure,
          errorMessage: _describe(error),
        ),
      );
      if (!silent) rethrow;
    } finally {
      _busy = false;
    }
  }

  /// 推上去。撞冲突返回 null（调用方重新合并后再来一次）。
  Future<AppStateRecord?> _push(
    GatewayClient client, {
    required int baseRev,
    required PlaylistBackupMerge merge,
  }) async {
    final payload = PlaylistBackupPayload(
      playlists: merge.playlists,
      deleted: merge.deleted,
    );
    try {
      return await client.writeAppState(
        playlistBackupName,
        baseRev: baseRev,
        data: payload.toJson(),
      );
    } on AppStateConflict {
      return null;
    }
  }

  Future<void> _applyLocally(PlaylistBackupMerge merge) async {
    _applying = true;
    try {
      await ref
          .read(localPlaylistsProvider.notifier)
          .applyFromSync(portablePlaylistRows(merge.playlists));
      _knownIds = [
        for (final playlist in ref.read(localPlaylistsProvider)) playlist.id,
      ];
    } finally {
      _applying = false;
    }
  }

  Future<void> _persistTombstones() {
    return _preferences.setString(
      _prefsTombstones,
      jsonEncode(<String, int>{
        for (final entry in _tombstones.entries)
          entry.key: entry.value.toUtc().millisecondsSinceEpoch,
      }),
    );
  }

  Map<String, DateTime> _decodeTombstones(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final out = <String, DateTime>{};
      for (final entry in decoded.entries) {
        final ms = entry.value;
        final value = ms is int ? ms : int.tryParse('$ms');
        if (value == null || value <= 0) continue;
        out[entry.key.toString()] = DateTime.fromMillisecondsSinceEpoch(
          value,
          isUtc: true,
        );
      }
      return out;
    } catch (_) {
      return const {};
    }
  }

  String _describe(Object error) {
    if (error is GatewayException) return error.displayMessage;
    if (error is AppStateConflict) return '备份刚被另一台设备改过，稍后会自动重试';
    return '备份失败：$error';
  }
}

final playlistBackupControllerProvider =
    AsyncNotifierProvider<PlaylistBackupController, PlaylistBackupState>(
      PlaylistBackupController.new,
    );
