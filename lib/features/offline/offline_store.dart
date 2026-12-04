import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/storage/settings_store.dart';
import 'offline_models.dart';

/// 离线索引：手机上已经存在的曲目清单。
///
/// 为什么不复用「下载历史」：那份历史是**一次性的下载记录**，上限 160 条、
/// 只记文件名，用来回答「我刚才下了什么」。离线索引要回答的是
/// 「哪些歌现在能离线听、占多少空间、文件还在不在」，是长期状态。
final offlineStoreProvider = NotifierProvider<OfflineStore, List<OfflineEntry>>(
  OfflineStore.new,
);

class OfflineStore extends Notifier<List<OfflineEntry>> {
  static const String prefsKey = 'offline_index_v1';

  @override
  List<OfflineEntry> build() {
    final prefs = ref.read(sharedPreferencesProvider);
    final raw = prefs.getStringList(prefsKey) ?? const <String>[];
    final entries = raw
        .map(OfflineEntry.tryDecode)
        .whereType<OfflineEntry>()
        .where((entry) => entry.trackId.isNotEmpty)
        .toList();
    entries.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return entries;
  }

  int get totalBytes =>
      state.fold<int>(0, (sum, entry) => sum + entry.bytes);

  OfflineEntry? find(String source, String trackId) {
    final key = offlineKey(source, trackId);
    for (final entry in state) {
      if (entry.key == key) return entry;
    }
    return null;
  }

  bool contains(String source, String trackId) =>
      find(source, trackId) != null;

  Future<void> upsert(OfflineEntry entry) async {
    final next = [
      entry,
      for (final item in state)
        if (item.key != entry.key) item,
    ];
    state = next;
    await _persist();
  }

  Future<void> remove(String key) async {
    state = state.where((entry) => entry.key != key).toList(growable: false);
    await _persist();
  }

  /// 启动后对账一次：索引里有、磁盘上没有的，直接删掉记录。
  ///
  /// 只检查索引里的条目，不遍历目录 —— 2.3 万首的库遍历不起。
  Future<void> reconcile() async {
    if (state.isEmpty) return;
    final survivors = <OfflineEntry>[];
    var changed = false;
    for (final entry in state) {
      final file = await entry.resolveFile();
      if (await file.exists() && await file.length() > 0) {
        survivors.add(entry);
      } else {
        changed = true;
      }
    }
    if (!changed) return;
    state = survivors;
    await _persist();
  }

  Future<void> _persist() async {
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setStringList(
      prefsKey,
      [for (final entry in state) jsonEncode(entry.toJson())],
    );
  }
}
