import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/storage/playback_history_store.dart';
import 'package:cy_shine_music/core/storage/settings_store.dart';

PlaybackHistoryEntry _entry(
  String id,
  DateTime playedAt, {
  String? title,
}) {
  return PlaybackHistoryEntry(
    id: id,
    title: title ?? '歌曲$id',
    artist: '歌手',
    album: '专辑',
    sourceLabel: '网易云',
    playedAt: playedAt,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('同一 id 重复播放只留一条，并更新到最前', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = PlaybackHistoryStore(prefs);
    final base = DateTime(2026, 1, 1, 12);

    await store.record(_entry('a', base));
    await store.record(_entry('b', base.add(const Duration(seconds: 1))));
    await store.record(
      _entry(
        'a',
        base.add(const Duration(seconds: 2)),
        title: '歌曲A（重播）',
      ),
    );

    final recent = await store.recent();
    expect(recent.length, 2);
    expect(recent.first.id, 'a');
    expect(recent.first.title, '歌曲A（重播）');
    expect(recent.last.id, 'b');
  });

  test('最多保留 500 条，超出时裁掉最旧的', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = PlaybackHistoryStore(prefs);
    final base = DateTime(2026, 1, 1);

    for (var i = 0; i < kPlaybackHistoryLimit + 5; i++) {
      await store.record(_entry('$i', base.add(Duration(seconds: i))));
    }

    final recent = await store.recent();
    expect(recent.length, kPlaybackHistoryLimit);
    expect(recent.first.id, '${kPlaybackHistoryLimit + 4}');
    expect(recent.last.id, '5');
  });

  test('recent 支持返回更少的条数', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = PlaybackHistoryStore(prefs);
    final base = DateTime(2026, 1, 1);

    for (var i = 0; i < 8; i++) {
      await store.record(_entry('$i', base.add(Duration(seconds: i))));
    }

    final recent = await store.recent(limit: 3);
    expect(recent.map((item) => item.id), ['7', '6', '5']);
  });

  test('重新创建 store 仍能读到历史，clear 后清空', () async {
    final prefs = await SharedPreferences.getInstance();
    await PlaybackHistoryStore(
      prefs,
    ).record(_entry('a', DateTime(2026, 1, 1)));

    final reopened = PlaybackHistoryStore(prefs);
    expect((await reopened.recent()).single.id, 'a');

    await reopened.clear();
    expect(await reopened.recent(), isEmpty);
  });

  test('磁盘上的坏 JSON 和坏条目会被安全跳过', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('gateway_playback_history_v1', '{broken-json');
    expect(await PlaybackHistoryStore(prefs).recent(), isEmpty);

    // 一条 id 正常、一条缺 id、一条 playedAt 类型错误
    await prefs.setString(
      'gateway_playback_history_v1',
      '[{"id":"a","playedAt":1767225600000},'
          '{"playedAt":1767225600000},'
          '{"id":"b","playedAt":"oops"}]',
    );
    final recent = await PlaybackHistoryStore(prefs).recent();
    expect(recent.map((item) => item.id), ['a']);
  });

  test('序列化往返保留字段，坏数据返回 null', () {
    final entry = PlaybackHistoryEntry(
      id: 'wy:1:remote',
      title: '晴天',
      artist: '周杰伦',
      album: '叶惠美',
      sourceLabel: '网易云',
      coverUrl: 'https://example.com/c.jpg',
      localPath: null,
      playedAt: DateTime.fromMillisecondsSinceEpoch(1767225600000),
    );
    final restored = PlaybackHistoryEntry.tryFromJson(entry.toJson());
    expect(restored?.id, entry.id);
    expect(restored?.title, entry.title);
    expect(restored?.coverUrl, entry.coverUrl);
    expect(restored?.playedAt, entry.playedAt);

    expect(PlaybackHistoryEntry.tryFromJson(const {}), isNull);
    expect(
      PlaybackHistoryEntry.tryFromJson(const {'id': 'a', 'playedAt': 'x'}),
      isNull,
    );
  });

  test('provider record 后会刷新可 watch 的列表', () async {
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    expect(await container.read(playbackHistoryProvider.future), isEmpty);

    await container.read(playbackHistoryProvider.notifier).record(
      _entry('a', DateTime(2026, 1, 1)),
    );

    final list = container.read(playbackHistoryProvider).valueOrNull;
    expect(list?.single.id, 'a');
  });
}
