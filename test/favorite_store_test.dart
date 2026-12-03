import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/models/music_info.dart';
import 'package:cy_shine_music/core/storage/favorite_store.dart';
import 'package:cy_shine_music/core/storage/settings_store.dart';

FavoriteTrack _track(
  String id, {
  DateTime? addedAt,
  MusicInfo? music,
  String? localPath,
}) {
  return FavoriteTrack(
    id: id,
    title: '歌曲$id',
    artist: '歌手',
    album: '专辑',
    sourceLabel: '网易云',
    addedAt: addedAt ?? DateTime(2026, 1, 1),
    music: music,
    localPath: localPath,
  );
}

MusicInfo _music() => MusicInfo.fromJson(const {
  'id': 'song-a',
  'name': '歌曲a',
  'singer': '歌手',
  'source': 'wy',
  'interval': '03:00',
  'meta': {
    'songId': 'song-a',
    'albumName': '专辑',
    'qualitys': [
      {'type': 'flac'},
    ],
  },
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('toggle 添加后再 toggle 可取消，且状态幂等', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = FavoriteStore(prefs);

    expect(await store.isFavorite('a'), isFalse);

    expect(await store.toggle(_track('a')), isTrue);
    expect(await store.isFavorite('a'), isTrue);
    expect((await store.all()).single.id, 'a');

    expect(await store.toggle(_track('a')), isFalse);
    expect(await store.isFavorite('a'), isFalse);
    expect(await store.all(), isEmpty);
  });

  test('重复添加同一 id 不会产生两条记录', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = FavoriteStore(prefs);

    await store.toggle(_track('a'));
    // 已收藏时再 toggle 是取消；再用一次 toggle 才是重新收藏。
    await store.toggle(_track('a'));
    await store.toggle(_track('a'));

    final all = await store.all();
    expect(all.length, 1);
    expect(all.single.id, 'a');
  });

  test('最新收藏排最前', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = FavoriteStore(prefs);

    await store.toggle(_track('a', addedAt: DateTime(2026, 1, 1)));
    await store.toggle(_track('b', addedAt: DateTime(2026, 1, 2)));

    expect((await store.all()).map((item) => item.id), ['b', 'a']);
  });

  test('收藏会持久化，重新创建 store 仍能读到', () async {
    final prefs = await SharedPreferences.getInstance();
    await FavoriteStore(prefs).toggle(_track('a'));

    final reopened = FavoriteStore(prefs);
    expect(await reopened.isFavorite('a'), isTrue);
    expect((await reopened.all()).single.title, '歌曲a');
  });

  test('music 与 localPath 都能序列化往返', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = FavoriteStore(prefs);

    await store.toggle(_track('a', music: _music()));
    final remote = (await FavoriteStore(prefs).all()).single;
    expect(remote.music?.id, 'song-a');
    expect(remote.music?.name, '歌曲a');

    await store.toggle(_track('file:/tmp/a.flac', localPath: '/tmp/a.flac'));
    final local = (await FavoriteStore(prefs).all()).first;
    expect(local.localPath, '/tmp/a.flac');
  });

  test('坏 JSON 与坏条目会被安全跳过，clear 清空全部', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('gateway_favorites_v1', '{broken-json');
    expect(await FavoriteStore(prefs).all(), isEmpty);

    await prefs.setString(
      'gateway_favorites_v1',
      '[{"id":"a","addedAt":1767225600000},'
          '{"addedAt":1767225600000},'
          '{"id":"b"}]',
    );
    expect(
      (await FavoriteStore(prefs).all()).map((item) => item.id),
      ['a'],
    );

    await FavoriteStore(prefs).clear();
    expect(prefs.getString('gateway_favorites_v1'), isNull);
  });

  test('provider toggle 后 favoriteIdsProvider 同步变化', () async {
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    expect(await container.read(favoritesProvider.future), isEmpty);
    expect(container.read(favoriteIdsProvider), isEmpty);

    final liked = await container
        .read(favoritesProvider.notifier)
        .toggle(_track('a'));
    expect(liked, isTrue);
    expect(container.read(favoriteIdsProvider), {'a'});

    await container.read(favoritesProvider.notifier).toggle(_track('a'));
    expect(container.read(favoriteIdsProvider), isEmpty);
  });
}
