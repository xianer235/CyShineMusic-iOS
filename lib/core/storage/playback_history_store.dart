import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_info.dart';
import '../services/app_logger.dart';
import 'settings_store.dart';

/// 播放历史最多保留的条数。
///
/// 500 条 JSON 大约 100KB，放在 shared_preferences 里完全够用；
/// 再往上收益已经很低（用户翻不到那么远），只会拖慢每次写入。
const int kPlaybackHistoryLimit = 500;

const String _kPlaybackHistoryKey = 'gateway_playback_history_v1';

/// 一条播放记录。
///
/// [id] 与 `QueueItem.id` / `PlayerTrack.id` 同规则：
/// - 本地：`<下载记录 id>:local`
/// - 远程：`<音源 code>:<歌曲 id>:remote`
///
/// 同规则是为了让「最近播放」跳转播放时可以直接用它反查，不需要再做一层映射；
/// 也让同一首歌曲的不同音质命中同一个 id，历史里不会出现多条。
class PlaybackHistoryEntry {
  const PlaybackHistoryEntry({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.sourceLabel,
    required this.playedAt,
    this.coverUrl,
    this.localPath,
    this.music,
  });

  final String id;
  final String title;
  final String artist;
  final String album;
  final String sourceLabel;
  final String? coverUrl;
  final String? localPath;

  /// 远程歌曲的音源引用。
  ///
  /// 没有它，「最近播放」只能显示歌名却点不回去——直链有有效期不能存，
  /// 只能存 MusicInfo 到播放时重新解析。本地歌曲靠 [localPath] 播放。
  final MusicInfo? music;
  final DateTime playedAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    'sourceLabel': sourceLabel,
    if (coverUrl != null) 'cover': coverUrl,
    if (localPath != null) 'localPath': localPath,
    if (music != null) 'music': music!.toJson(),
    // 存毫秒时间戳：比 ISO 字符串短，也不用担心时区解析差异。
    'playedAt': playedAt.millisecondsSinceEpoch,
  };

  /// 坏数据返回 null，由调用方整条丢掉，避免一条脏记录拖垮整个历史列表。
  static PlaybackHistoryEntry? tryFromJson(Map<String, dynamic> json) {
    final id = (json['id'] as String?)?.trim();
    if (id == null || id.isEmpty) return null;
    final playedAtMs = json['playedAt'];
    if (playedAtMs is! int) return null;
    MusicInfo? music;
    final musicJson = json['music'];
    if (musicJson is Map) {
      try {
        music = MusicInfo.fromJson(Map<String, dynamic>.from(musicJson));
      } catch (_) {
        // 音源结构变过就退化成「看得到、点不回去」，不要丢掉整条历史。
        music = null;
      }
    }
    return PlaybackHistoryEntry(
      id: id,
      title: (json['title'] as String?) ?? '',
      artist: (json['artist'] as String?) ?? '',
      album: (json['album'] as String?) ?? '',
      sourceLabel: (json['sourceLabel'] as String?) ?? '',
      coverUrl: json['cover'] as String?,
      localPath: json['localPath'] as String?,
      music: music,
      playedAt: DateTime.fromMillisecondsSinceEpoch(playedAtMs),
    );
  }

  @override
  String toString() => 'PlaybackHistoryEntry($id, $title)';
}

/// 最近播放的本地存储。
///
/// 独立于 AppSettings：播放历史写得很频繁，而且随时可以清空，
/// 没必要参与设置同步，也避免每次切歌都去重写那份设置大对象。
class PlaybackHistoryStore {
  PlaybackHistoryStore(this._prefs);

  final SharedPreferences _prefs;

  /// 按「最近在前」返回。默认最多 500 条，也可以传更小的 limit 给摘要卡片用。
  Future<List<PlaybackHistoryEntry>> recent({
    int limit = kPlaybackHistoryLimit,
  }) async {
    final entries = _decode(_prefs.getString(_kPlaybackHistoryKey));
    if (limit >= entries.length) return entries;
    return List<PlaybackHistoryEntry>.unmodifiable(entries.take(limit));
  }

  /// 记一次播放。
  ///
  /// 同一个 id 先删旧再插到最前，等价于「去重 + 更新时间」；
  /// 超过上限从尾部裁掉最旧的。写入失败只记日志：
  /// 历史属于锦上添花的数据，绝不能因为它影响正在播放的歌。
  Future<void> record(PlaybackHistoryEntry entry) async {
    if (entry.id.trim().isEmpty) return;
    final current = _decode(_prefs.getString(_kPlaybackHistoryKey));
    final merged = <PlaybackHistoryEntry>[
      entry,
      ...current.where((item) => item.id != entry.id),
    ];
    await _write(merged.take(kPlaybackHistoryLimit));
  }

  Future<void> clear() async {
    try {
      await _prefs.remove(_kPlaybackHistoryKey);
    } catch (error) {
      unawaited(AppLogger.write('playback-history', '清空失败: $error'));
    }
  }

  Future<void> _write(Iterable<PlaybackHistoryEntry> entries) async {
    try {
      final payload = jsonEncode(
        entries.map((entry) => entry.toJson()).toList(growable: false),
      );
      await _prefs.setString(_kPlaybackHistoryKey, payload);
    } catch (error) {
      // 磁盘满、热重启导致 prefs 不可用等情况都可能走到这里，静默降级即可。
      unawaited(AppLogger.write('playback-history', '写入失败: $error'));
    }
  }

  /// 磁盘顺序就是「最新在前」，这里只做去重和截断，不再按时间重排。
  ///
  /// 不重排是刻意的：同一毫秒内连续记录两首歌时，按时间排序的顺序不稳定，
  /// 而插入顺序恰好就是我们想要的先后。
  static List<PlaybackHistoryEntry> _decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return const <PlaybackHistoryEntry>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <PlaybackHistoryEntry>[];
      final seen = <String>{};
      final entries = <PlaybackHistoryEntry>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final entry = PlaybackHistoryEntry.tryFromJson(
          Map<String, dynamic>.from(item),
        );
        if (entry == null || !seen.add(entry.id)) continue;
        entries.add(entry);
        if (entries.length >= kPlaybackHistoryLimit) break;
      }
      return List<PlaybackHistoryEntry>.unmodifiable(entries);
    } catch (_) {
      // 版本迁移、手改文件都可能留下坏 JSON，读不出来就当空历史。
      return const <PlaybackHistoryEntry>[];
    }
  }
}

final playbackHistoryStoreProvider = Provider<PlaybackHistoryStore>((ref) {
  return PlaybackHistoryStore(ref.watch(sharedPreferencesProvider));
});

/// 最近播放页 watch 这个 provider；record 之后会自动刷新列表。
class PlaybackHistoryNotifier
    extends AsyncNotifier<List<PlaybackHistoryEntry>> {
  PlaybackHistoryStore get _store => ref.read(playbackHistoryStoreProvider);

  @override
  Future<List<PlaybackHistoryEntry>> build() => _store.recent();

  Future<void> record(PlaybackHistoryEntry entry) async {
    await _store.record(entry);
    state = AsyncData(await _store.recent());
  }

  Future<void> clear() async {
    await _store.clear();
    state = const AsyncData(<PlaybackHistoryEntry>[]);
  }
}

final playbackHistoryProvider =
    AsyncNotifierProvider<PlaybackHistoryNotifier, List<PlaybackHistoryEntry>>(
      PlaybackHistoryNotifier.new,
    );
