import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/app_logger.dart';
import 'settings_store.dart';

/// 失败记录的有效期：24 小时内不再重试，过了就重新给它一次机会。
///
/// 有些失败是暂时的（网络抖动、平台临时限流），永久拉黑会让用户
/// 永远播不了那首歌；24 小时是个折中。
const Duration kFailedTrackTtl = Duration(hours: 24);

/// 黑名单条数上限。超过就丢最旧的，防止一个坏音源把磁盘写爆。
const int kFailedTrackLimit = 200;

const String _kFailedTracksKey = 'gateway_failed_tracks_v1';

class _FailedEntry {
  const _FailedEntry({required this.failedAt, this.reason});

  final DateTime failedAt;
  final String? reason;

  Map<String, dynamic> toJson() => {
    'failedAt': failedAt.millisecondsSinceEpoch,
    if (reason != null && reason!.isNotEmpty) 'reason': reason,
  };

  static _FailedEntry? tryFromJson(Map<String, dynamic> json) {
    final failedAtMs = json['failedAt'];
    if (failedAtMs is! int) return null;
    return _FailedEntry(
      failedAt: DateTime.fromMillisecondsSinceEpoch(failedAtMs),
      reason: json['reason'] as String?,
    );
  }
}

/// 播放失败黑名单。
///
/// 目的很具体：某个音源解析不出直链时，自动播放/下一首不要在同一首歌上
/// 反复卡住，直接跳过。所以只需要「id + 失败时间」，不需要存整首歌。
class FailedTrackStore {
  FailedTrackStore(this._prefs, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final SharedPreferences _prefs;

  /// 允许测试注入可控时钟，24 小时边界才好写单测。
  final DateTime Function() _clock;

  /// 记一条失败。重复失败会刷新时间，等于「再等 24 小时」。
  Future<void> markFailed(String id, {String? reason}) async {
    final key = id.trim();
    if (key.isEmpty) return;
    final now = _clock();
    final alive = _prune(_readRaw(), now)
      ..[key] = _FailedEntry(failedAt: now, reason: reason);
    await _write(_trim(alive));
  }

  /// 批量记失败：一次读盘一次写盘。
  ///
  /// 列表探测一次可能返回十几首没音源的歌，逐条 [markFailed] 会把同一份
  /// JSON 读写十几遍，没必要。
  Future<void> markAllFailed(Iterable<String> ids, {String? reason}) async {
    final now = _clock();
    final alive = _prune(_readRaw(), now);
    var changed = false;
    for (final id in ids) {
      final key = id.trim();
      if (key.isEmpty) continue;
      alive[key] = _FailedEntry(failedAt: now, reason: reason);
      changed = true;
    }
    if (!changed) return;
    await _write(_trim(alive));
  }

  /// 24 小时内失败过则返回 true。读取时顺手清掉过期项，
  /// 这样就算用户很久不播放，黑名单也不会无限增长。
  Future<bool> isBlocked(String id) async {
    final key = id.trim();
    if (key.isEmpty) return false;
    final raw = _readRaw();
    if (raw.isEmpty) return false;
    final now = _clock();
    final alive = _prune(raw, now);
    if (alive.length != raw.length) {
      await _write(alive);
    }
    return alive.containsKey(key);
  }

  /// 一次读出当前所有仍在封锁期的 id。
  ///
  /// 播放器判断「下一首」时必须同步决策，不能为每一首 await 一次读盘；
  /// 所以启动时读一次放进内存，之后只往内存里追加。顺带清掉过期项，
  /// 避免「用户很久没播、黑名单却一直不瘦身」。
  Future<Set<String>> blockedIds() async {
    final raw = _readRaw();
    if (raw.isEmpty) return const <String>{};
    final alive = _prune(raw, _clock());
    if (alive.length != raw.length) {
      await _write(alive);
    }
    return Set<String>.unmodifiable(alive.keys);
  }

  /// 主动清理过期项。大部分场景不需要手动调用，
  /// [isBlocked] 已经在读了，这里留给设置页的「清理缓存」之类入口。
  Future<void> clearExpired() async {
    final raw = _readRaw();
    if (raw.isEmpty) return;
    final alive = _prune(raw, _clock());
    if (alive.length != raw.length) {
      await _write(alive);
    }
  }

  Future<void> clear() async {
    try {
      await _prefs.remove(_kFailedTracksKey);
    } catch (error) {
      unawaited(AppLogger.write('failed-track', '清空失败: $error'));
    }
  }

  bool _isExpired(_FailedEntry entry, DateTime now) {
    final age = now.difference(entry.failedAt);
    // age 为负说明系统时钟被往回拨了。此时无法判断真实间隔，
    // 当作过期处理，避免留下一条永远不过期的记录。
    return age.isNegative || age >= kFailedTrackTtl;
  }

  Map<String, _FailedEntry> _prune(
    Map<String, _FailedEntry> entries,
    DateTime now,
  ) {
    final alive = <String, _FailedEntry>{};
    entries.forEach((id, entry) {
      if (!_isExpired(entry, now)) alive[id] = entry;
    });
    return alive;
  }

  Map<String, _FailedEntry> _trim(Map<String, _FailedEntry> entries) {
    if (entries.length <= kFailedTrackLimit) return entries;
    final sorted = entries.entries.toList()
      ..sort((a, b) => b.value.failedAt.compareTo(a.value.failedAt));
    return {
      for (final entry in sorted.take(kFailedTrackLimit))
        entry.key: entry.value,
    };
  }

  Map<String, _FailedEntry> _readRaw() {
    final raw = _prefs.getString(_kFailedTracksKey);
    if (raw == null || raw.trim().isEmpty) return <String, _FailedEntry>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, _FailedEntry>{};
      final entries = <String, _FailedEntry>{};
      decoded.forEach((key, value) {
        if (key is! String || value is! Map) return;
        final entry = _FailedEntry.tryFromJson(
          Map<String, dynamic>.from(value),
        );
        if (entry != null) entries[key] = entry;
      });
      return entries;
    } catch (_) {
      return <String, _FailedEntry>{};
    }
  }

  Future<void> _write(Map<String, _FailedEntry> entries) async {
    try {
      if (entries.isEmpty) {
        await _prefs.remove(_kFailedTracksKey);
        return;
      }
      final payload = {
        for (final entry in entries.entries) entry.key: entry.value.toJson(),
      };
      await _prefs.setString(_kFailedTracksKey, jsonEncode(payload));
    } catch (error) {
      // 黑名单只是跳过策略的辅助数据，写不进去就退化成「不跳过」，不影响播放。
      unawaited(AppLogger.write('failed-track', '写入失败: $error'));
    }
  }
}

final failedTrackStoreProvider = Provider<FailedTrackStore>((ref) {
  return FailedTrackStore(ref.watch(sharedPreferencesProvider));
});
