import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/playlists/playlist_models.dart';
import '../../features/playlists/playlist_store.dart';
import '../gateway/gateway_client.dart';
import '../gateway/gateway_identity.dart';
import '../gateway/gateway_models.dart';
import '../gateway/gateway_track_mapper.dart';
import '../models/music_info.dart';
import '../storage/settings_store.dart';

/// 把本地歌单里的「在线曲目」镜像成 music-dl 的手工歌单。
///
/// 和 [PlaylistBackupController] 的区别：
///   - 备份是网关 app-state 里的一份 JSON，只有手机能读，换机用；
///   - 镜像写进 music-dl 自己的 collections 表，电脑网页端也能看到。
///
/// 为什么只镜像在线曲目：music-dl 的歌单只存「来源 + 歌曲 id」。手机本地
/// 文件和离线副本没有在线来源，写过去只会变成一堆点不开的空引用；所以它们
/// 继续只留在手机的歌单里。这是双向共存，不是把本地歌单搬走。
///
/// 删歌也只删「上次由我们加进去、现在本地不要了」的那些：网页端自己加的歌
/// 不会被动。这条记录放在本机 prefs，新手机第一次同步不会删任何东西。
const String _prefsEnabled = 'playlist_mirror_enabled_v1';
const String _prefsMirroredTracks = 'playlist_mirror_tracks_v1';
const Duration _debounce = Duration(seconds: 6);
const int _batchSize = 100;

/// 写在 music-dl 歌单描述里的标记：换机或映射丢失后靠它找回同一张歌单。
String mirrorMarker(String playlistId) => 'cyshine-mirror:$playlistId';

enum PlaylistMirrorPhase { disabled, idle, syncing, failure }

class PlaylistMirrorState {
  const PlaylistMirrorState({
    required this.enabled,
    required this.phase,
    this.lastSyncedAt,
    this.mirroredCount = 0,
    this.errorMessage,
    this.needsGatewayUpgrade = false,
  });

  final bool enabled;
  final PlaylistMirrorPhase phase;
  final DateTime? lastSyncedAt;
  final int mirroredCount;
  final String? errorMessage;
  final bool needsGatewayUpgrade;

  bool get busy => phase == PlaylistMirrorPhase.syncing;

  PlaylistMirrorState copyWith({
    bool? enabled,
    PlaylistMirrorPhase? phase,
    DateTime? lastSyncedAt,
    int? mirroredCount,
    String? errorMessage,
    bool clearError = false,
    bool? needsGatewayUpgrade,
  }) {
    return PlaylistMirrorState(
      enabled: enabled ?? this.enabled,
      phase: phase ?? this.phase,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      mirroredCount: mirroredCount ?? this.mirroredCount,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      needsGatewayUpgrade: needsGatewayUpgrade ?? this.needsGatewayUpgrade,
    );
  }
}

class PlaylistMirrorController extends AsyncNotifier<PlaylistMirrorState> {
  late SharedPreferences _preferences;
  Timer? _timer;
  bool _ready = false;
  bool _busy = false;

  /// 当前身份能不能写 music-dl 集合（`library-write`）。镜像属于写服务器，
  /// 没有这项能力的人在控制器里强制停用 —— 该功能默认开启且改歌单自动同步，
  /// 只藏设置开关挡不住自动请求。
  bool _canWrite = true;

  @override
  Future<PlaylistMirrorState> build() async {
    _preferences = ref.read(sharedPreferencesProvider);
    ref.onDispose(() => _timer?.cancel());
    ref.listen<List<LocalPlaylist>>(localPlaylistsProvider, (_, _) {
      if (!_ready) return;
      if (!_canWrite) return;
      _timer?.cancel();
      _timer = Timer(_debounce, () => unawaited(syncNow()));
    });

    // 身份解析出来（或权限被改）时重建：没有 library-write 就强制停用。
    final identity = ref.watch(gatewayIdentityProvider).valueOrNull;
    _canWrite = identity == null || identity.has(GatewayCapability.libraryWrite);
    final prefEnabled = _preferences.getBool(_prefsEnabled) ?? true;
    final enabled = prefEnabled && _canWrite;
    Timer.run(() => unawaited(_initialize()));
    return PlaylistMirrorState(
      enabled: enabled,
      phase: enabled
          ? PlaylistMirrorPhase.idle
          : PlaylistMirrorPhase.disabled,
    );
  }

  Future<void> _initialize() async {
    _ready = true;
    final current = state.valueOrNull;
    if (current == null || !current.enabled) return;
    if (ref.read(gatewayClientProvider) == null) return;
    await syncNow();
  }

  Future<void> setEnabled(bool value) async {
    await _preferences.setBool(_prefsEnabled, value);
    final current = state.valueOrNull ?? await future;
    final effective = value && _canWrite;
    state = AsyncData(
      current.copyWith(
        enabled: effective,
        phase: effective
            ? PlaylistMirrorPhase.idle
            : PlaylistMirrorPhase.disabled,
        clearError: true,
        needsGatewayUpgrade: false,
      ),
    );
    if (effective) await syncNow();
  }

  /// `silent=true` 时不把错误抛给调用方（自动同步不该弹提示）。
  Future<void> syncNow({bool silent = true}) async {
    if (_busy) return;
    if (!_canWrite) {
      if (!silent) {
        throw const GatewayException(
          GatewayErrorKind.forbiddenCapability,
          '当前身份不能写服务器库，无法把歌单同步到 music-dl',
        );
      }
      return;
    }
    final current = state.valueOrNull;
    if (current == null || !current.enabled) {
      if (!silent) {
        throw const GatewayException(
          GatewayErrorKind.notConfigured,
          '同步到 music-dl 的开关没开',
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
      current.copyWith(phase: PlaylistMirrorPhase.syncing, clearError: true),
    );

    try {
      final collections = await client.libraryCollections();
      final byId = <String, NasCollection>{
        for (final collection in collections) collection.id: collection,
      };
      var mirrored = 0;
      final failures = <String>[];
      for (final playlist in ref.read(localPlaylistsProvider)) {
        try {
          if (await _mirrorOne(client, playlist, byId)) mirrored++;
        } catch (error) {
          failures.add('${playlist.name}: ${_describe(error)}');
        }
      }

      final now = DateTime.now();
      if (failures.isNotEmpty) {
        state = AsyncData(
          current.copyWith(
            phase: PlaylistMirrorPhase.failure,
            lastSyncedAt: now,
            mirroredCount: mirrored,
            errorMessage: failures.join('；'),
          ),
        );
        if (!silent) throw GatewayException(GatewayErrorKind.server, failures.join('；'));
        return;
      }
      state = AsyncData(
        current.copyWith(
          phase: PlaylistMirrorPhase.idle,
          lastSyncedAt: now,
          mirroredCount: mirrored,
          clearError: true,
          needsGatewayUpgrade: false,
        ),
      );
    } on GatewayException catch (error) {
      state = AsyncData(
        current.copyWith(
          phase: PlaylistMirrorPhase.failure,
          errorMessage: error.displayMessage,
          needsGatewayUpgrade: error.kind == GatewayErrorKind.notFound,
        ),
      );
      if (!silent) rethrow;
    } catch (error) {
      state = AsyncData(
        current.copyWith(
          phase: PlaylistMirrorPhase.failure,
          errorMessage: '同步到 music-dl 失败：$error',
        ),
      );
      if (!silent) rethrow;
    } finally {
      _busy = false;
    }
  }

  Future<bool> _mirrorOne(
    GatewayClient client,
    LocalPlaylist playlist,
    Map<String, NasCollection> byId,
  ) async {
    final desired = <MusicInfo>[];
    for (final track in playlist.tracks) {
      final music = track.musicInfo;
      if (music == null || music.id.trim().isEmpty) continue;
      final source = gatewaySourceCode(music.source);
      if (source.isEmpty || source == 'local' || source == 'all') continue;
      desired.add(music);
    }
    // 空歌单不建：建一张空的只会让网页端多一个没用的集合。
    if (desired.isEmpty) return false;

    final marker = mirrorMarker(playlist.id);
    var collectionId = playlist.mirrorCollectionId;
    if (collectionId == null || collectionId.isEmpty || !byId.containsKey(collectionId)) {
      final found = byId.values.where(
        (item) => item.description.contains(marker),
      );
      collectionId = found.isEmpty ? null : found.first.id;
    }
    if (collectionId == null || collectionId.isEmpty) {
      collectionId = await client.createLibraryCollection(
        name: playlist.name,
        description: '由 CyShine 手机端同步 $marker',
      );
      byId[collectionId] = NasCollection(
        id: collectionId,
        name: playlist.name,
        description: marker,
        coverPath: null,
        kind: 'manual',
        source: 'local',
        trackCount: 0,
        createdAt: '',
      );
    }
    await ref
        .read(localPlaylistsProvider.notifier)
        .setMirrorCollectionId(playlist.id, collectionId);

    final serverCollection = byId[collectionId];
    if (serverCollection != null && serverCollection.name != playlist.name) {
      await client.renameLibraryCollection(collectionId, name: playlist.name);
      byId[collectionId] = NasCollection(
        id: serverCollection.id,
        name: playlist.name,
        description: serverCollection.description,
        coverPath: serverCollection.coverPath,
        kind: serverCollection.kind,
        source: serverCollection.source,
        trackCount: serverCollection.trackCount,
        createdAt: serverCollection.createdAt,
      );
    }

    final serverSongs = await client.libraryCollectionSongs(collectionId);
    final serverKeys = <String>{
      for (final song in serverSongs) _songKey(song.source, song.id),
    };
    final desiredKeys = <String>{
      for (final music in desired)
        _songKey(gatewaySourceCode(music.source), music.id),
    };
    final byKey = <String, MusicInfo>{
      for (final music in desired)
        _songKey(gatewaySourceCode(music.source), music.id): music,
    };

    final toAdd = <Map<String, dynamic>>[];
    for (final entry in byKey.entries) {
      if (serverKeys.contains(entry.key)) continue;
      final music = entry.value;
      toAdd.add(<String, dynamic>{
        'id': music.id,
        'source': gatewaySourceCode(music.source),
        'name': music.name,
        'artist': music.singer,
        'album': music.meta.albumName,
        'cover': music.meta.picUrl ?? '',
        'duration': _durationSeconds(music.interval),
        'extra': music.raw,
      });
    }
    for (final chunk in _chunks(toAdd, _batchSize)) {
      await client.addLibraryCollectionSongs(collectionId, chunk);
    }

    // 只删我们以前加过、现在本地也不要的歌；网页端自己加的不碰。
    final previous = _readMirroredTracks(playlist.id);
    final stale = <Map<String, dynamic>>[];
    for (final key in previous) {
      if (desiredKeys.contains(key) || !serverKeys.contains(key)) continue;
      final parts = key.split(':');
      if (parts.length < 2) continue;
      stale.add(<String, dynamic>{'id': parts.sublist(1).join(':'), 'source': parts.first});
    }
    for (final chunk in _chunks(stale, _batchSize)) {
      await client.removeLibraryCollectionSongs(collectionId, chunk);
    }

    await _writeMirroredTracks(playlist.id, desiredKeys.toList()..sort());
    return true;
  }

  String _songKey(String source, String id) =>
      '${source.trim().toLowerCase()}:${id.trim()}';

  int _durationSeconds(String? interval) {
    final parts = (interval ?? '').split(':');
    if (parts.length != 2) return 0;
    final minutes = int.tryParse(parts.first.trim());
    final seconds = int.tryParse(parts.last.trim());
    if (minutes == null || seconds == null) return 0;
    return minutes * 60 + seconds;
  }

  Iterable<List<T>> _chunks<T>(List<T> items, int size) sync* {
    for (var i = 0; i < items.length; i += size) {
      yield items.sublist(i, (i + size < items.length) ? i + size : items.length);
    }
  }

  Set<String> _readMirroredTracks(String playlistId) {
    final raw = _preferences.getString(_prefsMirroredTracks);
    if (raw == null || raw.isEmpty) return const <String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const <String>{};
      final value = decoded[playlistId];
      if (value is! List) return const <String>{};
      return value.map((item) => item.toString()).toSet();
    } catch (_) {
      return const <String>{};
    }
  }

  Future<void> _writeMirroredTracks(String playlistId, List<String> keys) async {
    final raw = _preferences.getString(_prefsMirroredTracks);
    final map = <String, dynamic>{};
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) map.addAll(Map<String, dynamic>.from(decoded));
      } catch (_) {
        // 坏数据直接重建，别让一份坏 JSON 让整个同步永远失败。
      }
    }
    map[playlistId] = keys;
    await _preferences.setString(_prefsMirroredTracks, jsonEncode(map));
  }

  String _describe(Object error) {
    if (error is GatewayException) return error.displayMessage;
    return '$error';
  }
}

final playlistMirrorControllerProvider =
    AsyncNotifierProvider<PlaylistMirrorController, PlaylistMirrorState>(
  PlaylistMirrorController.new,
);
