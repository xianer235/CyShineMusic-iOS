import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_info.dart';
import '../services/app_logger.dart';
import 'settings_store.dart';

const String _kFavoritesKey = 'gateway_favorites_v1';

/// 一条本地收藏。
///
/// 收藏只落本机，与上游账号无关：上游接口经常变、账号也可能换，
/// 但「我听过并喜欢这首歌」这个事实应该是稳定的。
///
/// [music] 是可选的音源引用：远程歌曲靠它在点击时重新解析直链
/// （直链有有效期，不能存）；本地歌曲如果没有 [music]，则靠 [localPath] 播放。
class FavoriteTrack {
  const FavoriteTrack({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.sourceLabel,
    required this.addedAt,
    this.coverUrl,
    this.localPath,
    this.music,
  });

  /// 与 `QueueItem.id` / `PlayerTrack.id` 同规则，便于收藏列表直接反查播放。
  final String id;
  final String title;
  final String artist;
  final String album;
  final String sourceLabel;
  final String? coverUrl;
  final String? localPath;

  /// 远程歌曲的音源引用；本地收藏可能为空。
  final MusicInfo? music;
  final DateTime addedAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    'sourceLabel': sourceLabel,
    if (coverUrl != null) 'cover': coverUrl,
    if (localPath != null) 'localPath': localPath,
    // 音源信息能序列化就存，存不了（结构变过）也只是退化成不可播放，不影响收藏本身。
    if (music != null) 'music': music!.toJson(),
    'addedAt': addedAt.millisecondsSinceEpoch,
  };

  /// 坏数据返回 null。注意：即使 [music] 解析失败，只要 id 还在，
  /// 这条收藏仍然保留 —— 用户至少还能看到歌名，不至于整条消失。
  static FavoriteTrack? tryFromJson(Map<String, dynamic> json) {
    final id = (json['id'] as String?)?.trim();
    if (id == null || id.isEmpty) return null;
    final addedAtMs = json['addedAt'];
    if (addedAtMs is! int) return null;

    MusicInfo? music;
    final musicJson = json['music'];
    if (musicJson is Map) {
      try {
        music = MusicInfo.fromJson(Map<String, dynamic>.from(musicJson));
      } catch (_) {
        music = null;
      }
    }

    return FavoriteTrack(
      id: id,
      title: (json['title'] as String?) ?? '',
      artist: (json['artist'] as String?) ?? '',
      album: (json['album'] as String?) ?? '',
      sourceLabel: (json['sourceLabel'] as String?) ?? '',
      coverUrl: json['cover'] as String?,
      localPath: json['localPath'] as String?,
      music: music,
      addedAt: DateTime.fromMillisecondsSinceEpoch(addedAtMs),
    );
  }

  @override
  String toString() => 'FavoriteTrack($id, $title)';
}

/// 本地收藏存储。
///
/// 收藏量级不大（几十到几百条），和搜索历史一样直接存 JSON 字符串，
/// 不引入数据库，省一次 schema 迁移的成本。
class FavoriteStore {
  FavoriteStore(this._prefs);

  final SharedPreferences _prefs;

  /// 「最近收藏」在前。顺序由写入顺序保证，读取时不再重排：
  /// 同一毫秒收藏两首时，按时间排序的结果不稳定，插入顺序才是真实操作顺序。
  Future<List<FavoriteTrack>> all() async => _read();

  Future<bool> isFavorite(String id) async {
    final key = id.trim();
    if (key.isEmpty) return false;
    return _read().any((track) => track.id == key);
  }

  /// 切换收藏状态，返回切换后的结果。
  ///
  /// 已收藏则移除，未收藏则插到最前。写入失败时返回切换前的状态，
  /// 避免界面显示「已收藏」、重启后又悄悄消失。
  Future<bool> toggle(FavoriteTrack track) async {
    if (track.id.trim().isEmpty) return false;
    final current = _read();
    final exists = current.any((item) => item.id == track.id);
    final next = exists
        ? current.where((item) => item.id != track.id).toList(growable: false)
        : <FavoriteTrack>[track, ...current];
    final saved = await _write(next);
    return saved ? !exists : exists;
  }

  Future<void> clear() async {
    try {
      await _prefs.remove(_kFavoritesKey);
    } catch (error) {
      unawaited(AppLogger.write('favorite', '清空失败: $error'));
    }
  }

  /// 用合并后的结果整体替换本地收藏（云备份拉回用）。
  ///
  /// 与 [toggle] 不同：这里是「覆盖成合并后的那份」，顺序由调用方决定。
  Future<bool> replaceAll(Iterable<FavoriteTrack> tracks) =>
      _write(tracks.toList(growable: false));

  /// 当前所有收藏（同步读，供备份控制器判断哪些被删了）。
  List<FavoriteTrack> current() => _read();

  List<FavoriteTrack> _read() {
    final raw = _prefs.getString(_kFavoritesKey);
    if (raw == null || raw.trim().isEmpty) return const <FavoriteTrack>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <FavoriteTrack>[];
      final seen = <String>{};
      final tracks = <FavoriteTrack>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final track = FavoriteTrack.tryFromJson(
          Map<String, dynamic>.from(item),
        );
        if (track == null || !seen.add(track.id)) continue;
        tracks.add(track);
      }
      return List<FavoriteTrack>.unmodifiable(tracks);
    } catch (_) {
      return const <FavoriteTrack>[];
    }
  }

  Future<bool> _write(Iterable<FavoriteTrack> tracks) async {
    try {
      final payload = jsonEncode(
        tracks.map((track) => track.toJson()).toList(growable: false),
      );
      return await _prefs.setString(_kFavoritesKey, payload);
    } catch (error) {
      unawaited(AppLogger.write('favorite', '写入失败: $error'));
      return false;
    }
  }
}

final favoriteStoreProvider = Provider<FavoriteStore>((ref) {
  return FavoriteStore(ref.watch(sharedPreferencesProvider));
});

/// 收藏列表；UI watch 它来渲染「我的收藏」页。
class FavoriteNotifier extends AsyncNotifier<List<FavoriteTrack>> {
  FavoriteStore get _store => ref.read(favoriteStoreProvider);

  @override
  Future<List<FavoriteTrack>> build() => _store.all();

  Future<bool> toggle(FavoriteTrack track) async {
    final favorite = await _store.toggle(track);
    state = AsyncData(await _store.all());
    return favorite;
  }

  Future<void> refresh() async {
    state = AsyncData(await _store.all());
  }

  /// 云备份合并后写回本地：与服务器合并的结果立刻生效。
  Future<void> applyFromBackup(List<FavoriteTrack> tracks) async {
    await _store.replaceAll(tracks);
    state = AsyncData(await _store.all());
  }

  Future<void> clear() async {
    await _store.clear();
    state = const AsyncData(<FavoriteTrack>[]);
  }
}

final favoritesProvider =
    AsyncNotifierProvider<FavoriteNotifier, List<FavoriteTrack>>(
      FavoriteNotifier.new,
    );

/// 只关心「这首歌是不是收藏了」的地方（列表红心、播放页按钮）
/// watch 这个 provider，比每次读列表再遍历更省事，也会跟随收藏变化自动刷新。
final favoriteIdsProvider = Provider<Set<String>>((ref) {
  final favorites = ref.watch(favoritesProvider).valueOrNull;
  if (favorites == null) return const <String>{};
  return Set<String>.unmodifiable(favorites.map((track) => track.id));
});
