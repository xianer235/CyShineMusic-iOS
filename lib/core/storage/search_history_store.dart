import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'settings_store.dart';

/// 搜索历史最多保留的条数。再多也只是列表里的噪音。
const int kSearchHistoryLimit = 20;

const String _kSearchHistoryKey = 'gateway_search_history_v1';

/// 探索页搜索历史的本地存储。
///
/// 独立于 AppSettings：搜索历史变化频繁，而且属于可以随手清掉的数据，
/// 没必要参与设置同步，也避免每次搜索都去动那份大对象。
class SearchHistoryStore {
  SearchHistoryStore(this._prefs);

  final SharedPreferences _prefs;

  /// 按「最近在前」的顺序读出。磁盘内容可能是旧版本写的，读的时候顺手
  /// 去空、去重、截断，避免界面拿到脏数据。
  List<String> read() => _decode(_prefs.getStringList(_kSearchHistoryKey));

  /// 记一条关键词。重复搜索会把它提到最前，而不是留下两条。
  Future<List<String>> record(String keyword) async {
    final value = keyword.trim();
    if (value.isEmpty) return read();
    final next = <String>[value, ...read().where((item) => item != value)];
    return _write(next.take(kSearchHistoryLimit));
  }

  Future<List<String>> remove(String keyword) async {
    final next = read().where((item) => item != keyword);
    return _write(next);
  }

  Future<List<String>> clear() async {
    await _prefs.remove(_kSearchHistoryKey);
    return const <String>[];
  }

  Future<List<String>> _write(Iterable<String> entries) async {
    final list = List<String>.unmodifiable(entries);
    await _prefs.setStringList(_kSearchHistoryKey, list);
    return list;
  }

  static List<String> _decode(List<String>? raw) {
    if (raw == null || raw.isEmpty) return const <String>[];
    final seen = <String>{};
    final out = <String>[];
    for (final item in raw) {
      final value = item.trim();
      if (value.isEmpty || !seen.add(value)) continue;
      out.add(value);
      if (out.length >= kSearchHistoryLimit) break;
    }
    return List<String>.unmodifiable(out);
  }
}

/// 界面 watch 这个 provider 拿列表，增删都走 notifier，
/// 这样 chips 不用自己维护一份副本。
class SearchHistoryNotifier extends Notifier<List<String>> {
  late final SearchHistoryStore _store;

  @override
  List<String> build() {
    _store = SearchHistoryStore(ref.read(sharedPreferencesProvider));
    return _store.read();
  }

  Future<void> record(String keyword) async {
    state = await _store.record(keyword);
  }

  Future<void> remove(String keyword) async {
    state = await _store.remove(keyword);
  }

  Future<void> clear() async {
    state = await _store.clear();
  }
}

final searchHistoryProvider =
    NotifierProvider<SearchHistoryNotifier, List<String>>(
      SearchHistoryNotifier.new,
    );
