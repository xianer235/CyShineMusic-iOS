import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/features/offline/offline_models.dart';
import 'package:cy_shine_music/features/offline/offline_store.dart';

OfflineEntry _entry({
  String trackId = '1001',
  String title = '金石',
  int bytes = 20 * 1024 * 1024,
}) {
  return OfflineEntry(
    source: 'nas',
    trackId: trackId,
    title: title,
    artist: '某歌手',
    album: '某专辑',
    ext: 'flac',
    relativePath: 'Offline/nas/$trackId.flac',
    bytes: bytes,
    durationSec: 245,
    updatedAt: DateTime(2026, 12, 4).millisecondsSinceEpoch,
  );
}

Future<ProviderContainer> _container() async {
  final prefs = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('写入后能按来源+id 查到，并统计占用', () async {
    final container = await _container();
    final store = container.read(offlineStoreProvider.notifier);

    expect(store.find('nas', '1001'), isNull);
    await store.upsert(_entry());

    final found = store.find('nas', '1001');
    expect(found, isNotNull);
    expect(found!.title, '金石');
    expect(found.intervalLabel, '4:05');
    expect(found.sizeLabel, '20 MB');
    expect(store.totalBytes, 20 * 1024 * 1024);
    expect(store.contains('nas', '1001'), isTrue);
  });

  test('同一首重复写入只保留一条', () async {
    final container = await _container();
    final store = container.read(offlineStoreProvider.notifier);

    await store.upsert(_entry());
    await store.upsert(_entry(bytes: 5 * 1024 * 1024));

    expect(store.state.length, 1);
    expect(store.state.single.bytes, 5 * 1024 * 1024);
  });

  test('索引跨会话可恢复，坏记录被跳过', () async {
    final first = await _container();
    await first.read(offlineStoreProvider.notifier).upsert(_entry());

    // 模拟一条历史遗留的坏数据。
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(OfflineStore.prefsKey) ?? <String>[];
    await prefs.setStringList(OfflineStore.prefsKey, [...raw, '{oops']);

    final second = await _container();
    final entries = second.read(offlineStoreProvider);
    expect(entries.length, 1);
    expect(entries.single.title, '金石');
  });

  test('删除后索引同步清理', () async {
    final container = await _container();
    final store = container.read(offlineStoreProvider.notifier);

    await store.upsert(_entry());
    await store.remove(offlineKey('nas', '1001'));

    expect(store.state, isEmpty);
    expect(store.totalBytes, 0);
  });
}
