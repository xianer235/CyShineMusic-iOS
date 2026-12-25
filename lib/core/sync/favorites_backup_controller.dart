import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../gateway/gateway_client.dart';
import '../gateway/gateway_identity.dart';
import '../gateway/gateway_models.dart';
import '../storage/favorite_store.dart';
import '../storage/settings_store.dart';

/// 收藏歌曲在服务器上的那份备份（`/api/app-state/favorites`）。
///
/// 与歌单备份（`playlist_backup_controller.dart`）同一套原则，只是文档名
/// 不同，身份隔离由网关按令牌落目录完成：
///   - **本地是真相**：断网照常用，联网了再补传；
///   - **逐条合并**：同 id 取收藏时间较新的一份，两边独有的都留下；
///   - **删除有墓碑**：不然另一台设备会把刚取消收藏的歌又送回来。
///
/// 收藏通常只有几十到几百条，整份 JSON 几十 KB，放个人云备份空间。
const String favoritesBackupName = 'favorites';

const String _prefsEnabled = 'favorites_backup_enabled_v1';
const String _prefsLastSyncAt = 'favorites_backup_last_sync_at_v1';
const String _prefsTombstones = 'favorites_backup_tombstones_v1';

/// 批量取消收藏时别一首传一次。
const Duration _uploadDebounce = Duration(seconds: 4);

enum FavoritesBackupPhase { disabled, idle, syncing, failure }

class FavoritesBackupState {
  const FavoritesBackupState({
    required this.enabled,
    required this.phase,
    this.lastSyncedAt,
    this.errorMessage,
  });

  final bool enabled;
  final FavoritesBackupPhase phase;
  final DateTime? lastSyncedAt;
  final String? errorMessage;

  bool get busy => phase == FavoritesBackupPhase.syncing;

  FavoritesBackupState copyWith({
    bool? enabled,
    FavoritesBackupPhase? phase,
    DateTime? lastSyncedAt,
    String? errorMessage,
    bool clearError = false,
  }) {
    return FavoritesBackupState(
      enabled: enabled ?? this.enabled,
      phase: phase ?? this.phase,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

/// 服务器上的收藏备份长什么样，以及两边怎么合并。
///
/// 本机文件路径（`localPath`）是设备私有的，不上传也不参与比较；
/// 合并写回时如果本地同一条还在，会把本地路径补回去。
class FavoritesBackupPayload {
  const FavoritesBackupPayload({
    required this.tracks,
    this.deleted = const {},
  });

  final List<FavoriteTrack> tracks;

  /// 收藏 id → 取消收藏时间。
  final Map<String, DateTime> deleted;

  static const int schemaVersion = 1;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'schemaVersion': schemaVersion,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'favorites': [for (final track in tracks) _portableJson(track)],
      'deleted': <String, int>{
        for (final entry in deleted.entries)
          entry.key: entry.value.toUtc().millisecondsSinceEpoch,
      },
    };
  }

  /// 上传的那份不带 `localPath`：换手机后本地路径本来就不存在。
  static Map<String, dynamic> _portableJson(FavoriteTrack track) {
    final json = Map<String, dynamic>.from(track.toJson());
    json.remove('localPath');
    return json;
  }

  /// 服务器返回的 data 解不出来就当没有备份，不抛错。
  static FavoritesBackupPayload? tryDecode(Object? data) {
    final json = _asMap(data);
    if (json == null) return null;
    if (json['schemaVersion'] != schemaVersion) return null;

    final tracks = <FavoriteTrack>[];
    final seen = <String>{};
    final rawTracks = json['favorites'];
    if (rawTracks is List) {
      for (final item in rawTracks) {
        final map = _asMap(item);
        if (map == null) continue;
        final track = FavoriteTrack.tryFromJson(map);
        if (track != null && seen.add(track.id)) tracks.add(track);
      }
    }

    final deleted = <String, DateTime>{};
    final rawDeleted = json['deleted'];
    if (rawDeleted is Map) {
      for (final entry in rawDeleted.entries) {
        final id = entry.key.toString();
        final ms = entry.value;
        final value = ms is int ? ms : int.tryParse('$ms');
        if (value == null || value <= 0) continue;
        deleted[id] = DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
      }
    }
    return FavoritesBackupPayload(tracks: tracks, deleted: deleted);
  }
}

class FavoritesBackupMerge {
  const FavoritesBackupMerge({
    required this.tracks,
    required this.deleted,
    required this.writeLocal,
    required this.push,
  });

  final List<FavoriteTrack> tracks;
  final Map<String, DateTime> deleted;
  final bool writeLocal;
  final bool push;
}

/// 把本地的和服务器上的收藏合到一份。
FavoritesBackupMerge mergeFavoritesBackup({
  required FavoritesBackupPayload local,
  FavoritesBackupPayload? remote,
  Map<String, String> localPaths = const {},
}) {
  if (remote == null) {
    return FavoritesBackupMerge(
      tracks: local.tracks,
      deleted: local.deleted,
      writeLocal: false,
      push: true,
    );
  }

  final deleted = <String, DateTime>{...local.deleted};
  for (final entry in remote.deleted.entries) {
    final mine = deleted[entry.key];
    if (mine == null || entry.value.isAfter(mine)) {
      deleted[entry.key] = entry.value;
    }
  }

  bool tombstoned(FavoriteTrack track) {
    final at = deleted[track.id];
    return at != null && !track.addedAt.isAfter(at);
  }

  final byId = <String, FavoriteTrack>{};
  for (final track in remote.tracks) {
    if (tombstoned(track)) continue;
    byId[track.id] = track;
  }
  for (final track in local.tracks) {
    if (tombstoned(track)) continue;
    final existing = byId[track.id];
    if (existing == null || track.addedAt.isAfter(existing.addedAt)) {
      byId[track.id] = track;
    }
  }

  // 本地文件路径不参与同步：同 id 在本机还有的话补回去。
  final merged = <FavoriteTrack>[];
  for (final track in byId.values) {
    final localPath = track.localPath ?? localPaths[track.id];
    merged.add(
      localPath == null || localPath == track.localPath
          ? track
          : FavoriteTrack(
              id: track.id,
              title: track.title,
              artist: track.artist,
              album: track.album,
              sourceLabel: track.sourceLabel,
              coverUrl: track.coverUrl,
              localPath: localPath,
              music: track.music,
              addedAt: track.addedAt,
            ),
    );
  }
  // 与本地列表一致：最近收藏在前。
  merged.sort((a, b) => b.addedAt.compareTo(a.addedAt));

  return FavoritesBackupMerge(
    tracks: List<FavoriteTrack>.unmodifiable(merged),
    deleted: deleted,
    writeLocal:
        !_sameTracks(local.tracks, merged) ||
        !_sameDeleted(local.deleted, deleted),
    push:
        !_sameTracks(remote.tracks, merged) ||
        !_sameDeleted(remote.deleted, deleted),
  );
}

/// 只比可移植字段：本机路径不同不算变化，否则每次同步都白传一遍。
bool _sameTracks(List<FavoriteTrack> left, List<FavoriteTrack> right) {
  final a = left.map(_signature).toSet();
  final b = right.map(_signature).toSet();
  return a.length == b.length && a.containsAll(b);
}

String _signature(FavoriteTrack track) => '${track.id}|${track.title}|'
    '${track.artist}|${track.album}|${track.sourceLabel}|'
    '${track.addedAt.toUtc().millisecondsSinceEpoch}';

bool _sameDeleted(Map<String, DateTime> left, Map<String, DateTime> right) {
  if (left.length != right.length) return false;
  for (final entry in left.entries) {
    final other = right[entry.key];
    if (other == null) return false;
    if (other.toUtc().millisecondsSinceEpoch !=
        entry.value.toUtc().millisecondsSinceEpoch) {
      return false;
    }
  }
  return true;
}

Map<String, dynamic>? _asMap(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    try {
      return Map<String, dynamic>.from(value);
    } catch (_) {
      return null;
    }
  }
  return null;
}

class FavoritesBackupController extends AsyncNotifier<FavoritesBackupState> {
  late SharedPreferences _preferences;
  Timer? _timer;
  bool _ready = false;
  bool _busy = false;
  bool _applying = false;
  List<String> _knownIds = const [];
  Map<String, DateTime> _tombstones = const {};

  @override
  Future<FavoritesBackupState> build() async {
    _preferences = ref.read(sharedPreferencesProvider);
    _tombstones = _decodeTombstones(_preferences.getString(_prefsTombstones));
    _knownIds = [
      for (final track in ref.read(favoritesProvider).valueOrNull ?? const [])
        track.id,
    ];
    ref.onDispose(() => _timer?.cancel());
    ref.listen<AsyncValue<List<FavoriteTrack>>>(favoritesProvider, (_, next) {
      final tracks = next.valueOrNull;
      if (tracks == null) return;
      _onLocalChange(tracks);
    });

    final enabled = _preferences.getBool(_prefsEnabled) ?? true;
    final lastSyncedAt = DateTime.tryParse(
      _preferences.getString(_prefsLastSyncAt) ?? '',
    );
    Timer.run(() => unawaited(_initialize()));
    return FavoritesBackupState(
      enabled: enabled,
      phase: enabled
          ? FavoritesBackupPhase.idle
          : FavoritesBackupPhase.disabled,
      lastSyncedAt: lastSyncedAt,
    );
  }

  Future<void> _initialize() async {
    _ready = true;
    final current = state.valueOrNull;
    if (current == null || !current.enabled) return;
    if (ref.read(gatewayClientProvider) == null) return;
    if (!_canBackup) return;
    await _sync(silent: true);
  }

  /// 当前身份有没有云备份能力；身份未知（老网关/读取中）按有权限处理。
  bool get _canBackup {
    final identity = ref.read(gatewayIdentityProvider).valueOrNull;
    return identity == null || identity.has(GatewayCapability.backup);
  }

  Future<void> setEnabled(bool value) async {
    await _preferences.setBool(_prefsEnabled, value);
    final current = state.valueOrNull ?? await future;
    state = AsyncData(
      current.copyWith(
        enabled: value,
        phase: value ? FavoritesBackupPhase.idle : FavoritesBackupPhase.disabled,
        clearError: true,
      ),
    );
    if (value) {
      await _sync(silent: true);
    } else {
      _timer?.cancel();
    }
  }

  Future<void> syncNow() => _sync(silent: false);

  Future<void> onAppResumed() async {
    final current = state.valueOrNull;
    if (current?.enabled != true || current!.busy) return;
    if (!_canBackup) return;
    await _sync(silent: true);
  }

  void _onLocalChange(List<FavoriteTrack> next) {
    final ids = [for (final track in next) track.id];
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

  FavoritesBackupPayload _localPayload() {
    final tracks = ref.read(favoritesProvider).valueOrNull ?? const [];
    return FavoritesBackupPayload(
      tracks: List<FavoriteTrack>.unmodifiable(tracks),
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
        phase: FavoritesBackupPhase.syncing,
        clearError: true,
      ),
    );

    try {
      final localPaths = <String, String>{
        for (final track in ref.read(favoritesProvider).valueOrNull ?? const [])
          if (track.localPath != null) track.id: track.localPath!,
      };
      var record = await client.readAppState(favoritesBackupName);
      var remote = FavoritesBackupPayload.tryDecode(record.data);
      var merge = mergeFavoritesBackup(
        local: _localPayload(),
        remote: remote,
        localPaths: localPaths,
      );

      if (merge.writeLocal) await _applyLocally(merge);
      _tombstones = merge.deleted;
      await _persistTombstones();

      if (merge.push) {
        final written = await _push(client, baseRev: record.rev, merge: merge);
        if (written == null) {
          final latest = await client.readAppState(favoritesBackupName);
          remote = FavoritesBackupPayload.tryDecode(latest.data);
          merge = mergeFavoritesBackup(
            local: _localPayload(),
            remote: remote,
            localPaths: localPaths,
          );
          if (merge.writeLocal) await _applyLocally(merge);
          _tombstones = merge.deleted;
          await _persistTombstones();
          await _push(client, baseRev: latest.rev, merge: merge);
        }
      }

      final now = DateTime.now();
      await _preferences.setString(
        _prefsLastSyncAt,
        now.toUtc().toIso8601String(),
      );
      state = AsyncData(
        (state.valueOrNull ?? current).copyWith(
          phase: FavoritesBackupPhase.idle,
          lastSyncedAt: now,
          clearError: true,
        ),
      );
    } catch (error) {
      state = AsyncData(
        (state.valueOrNull ?? current).copyWith(
          phase: FavoritesBackupPhase.failure,
          errorMessage: _describe(error),
        ),
      );
      if (!silent) rethrow;
    } finally {
      _busy = false;
    }
  }

  Future<AppStateRecord?> _push(
    GatewayClient client, {
    required int baseRev,
    required FavoritesBackupMerge merge,
  }) async {
    final payload = FavoritesBackupPayload(
      tracks: merge.tracks,
      deleted: merge.deleted,
    );
    try {
      return await client.writeAppState(
        favoritesBackupName,
        baseRev: baseRev,
        data: payload.toJson(),
      );
    } on AppStateConflict {
      return null;
    }
  }

  Future<void> _applyLocally(FavoritesBackupMerge merge) async {
    _applying = true;
    try {
      await ref
          .read(favoritesProvider.notifier)
          .applyFromBackup(merge.tracks);
      _knownIds = [
        for (final track in ref.read(favoritesProvider).valueOrNull ?? const [])
          track.id,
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
    return '收藏备份失败：$error';
  }
}

final favoritesBackupControllerProvider =
    AsyncNotifierProvider<FavoritesBackupController, FavoritesBackupState>(
      FavoritesBackupController.new,
    );
