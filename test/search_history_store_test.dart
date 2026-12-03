import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/storage/search_history_store.dart';
import 'package:cy_shine_music/core/storage/settings_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('最新搜索排最前且重复关键词只留一条', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = SearchHistoryStore(prefs);

    await store.record('晴天');
    await store.record('稻香');
    expect(store.read(), ['稻香', '晴天']);

    await store.record('晴天');
    expect(store.read(), ['晴天', '稻香']);
    expect(store.read().where((item) => item == '晴天').length, 1);
  });

  test('最多保留 20 条，超出的老记录被挤掉', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = SearchHistoryStore(prefs);

    for (var i = 0; i < 25; i++) {
      await store.record('关键词$i');
    }

    final history = store.read();
    expect(history.length, kSearchHistoryLimit);
    expect(history.first, '关键词24');
    expect(history.last, '关键词5');
  });

  test('空白关键词不写历史，关键词自动去掉首尾空格', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = SearchHistoryStore(prefs);

    await store.record('   ');
    expect(store.read(), isEmpty);

    await store.record('  周杰伦  ');
    expect(store.read(), ['周杰伦']);
  });

  test('支持删除单条与清空全部', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = SearchHistoryStore(prefs);
    await store.record('A');
    await store.record('B');
    await store.record('C');

    await store.remove('B');
    expect(store.read(), ['C', 'A']);

    await store.clear();
    expect(store.read(), isEmpty);
  });

  test('重新创建 store 仍能读到之前写入的历史', () async {
    final prefs = await SharedPreferences.getInstance();
    await SearchHistoryStore(prefs).record('夜曲');

    final reopened = SearchHistoryStore(prefs);
    expect(reopened.read(), ['夜曲']);
  });

  test('provider 的增删会同步更新可 watch 的列表', () async {
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    expect(container.read(searchHistoryProvider), isEmpty);

    final notifier = container.read(searchHistoryProvider.notifier);
    await notifier.record('七里香');
    expect(container.read(searchHistoryProvider), ['七里香']);

    await notifier.remove('七里香');
    expect(container.read(searchHistoryProvider), isEmpty);
  });
}
