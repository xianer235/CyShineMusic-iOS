import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/api/music_api.dart';
import 'package:cy_shine_music/core/api/music_backend.dart';
import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/models/enums.dart';
import 'package:cy_shine_music/core/models/music_info.dart';
import 'package:cy_shine_music/core/models/search_category.dart';
import 'package:cy_shine_music/core/models/search_response.dart';
import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/features/search/search_controller.dart';

MusicInfo _music(String id) => MusicInfo(
  id: id,
  name: '歌曲 $id',
  singer: '歌手',
  source: MusicSource.wy,
  interval: '03:20',
  meta: const MusicMeta(
    songId: '1',
    albumName: '专辑',
    qualitys: <QualityOption>[],
    raw: <String, dynamic>{},
  ),
  raw: <String, dynamic>{},
);

GatewayCollection _collection(String id) => GatewayCollection(
  id: id,
  source: 'netease',
  name: '专辑 $id',
  coverPath: null,
  creator: '歌手',
  trackCount: 10,
);

class _RecordingApi extends MusicApi {
  int songCalls = 0;
  final List<SearchCategory> collectionCalls = <SearchCategory>[];
  final List<int> collectionPages = <int>[];
  bool failCollections = false;

  @override
  Future<SearchResponse> searchMusic({
    required String keyword,
    required MusicSource source,
    int page = 1,
    int limit = 30,
  }) async {
    songCalls++;
    return SearchResponse(
      list: [_music('s$page')],
      page: page,
      limit: limit,
      allPage: 3,
      total: 3,
      source: source,
    );
  }

  @override
  Future<GatewayCollectionPage> searchCollections({
    required String keyword,
    required MusicSource source,
    required SearchCategory category,
    int page = 1,
  }) async {
    collectionCalls.add(category);
    collectionPages.add(page);
    if (failCollections) {
      throw MusicBackendException('搜索专辑和歌单需要先在「音乐网关」里填好地址和令牌');
    }
    return GatewayCollectionPage(
      items: [_collection('${category.code}$page')],
      total: 40,
      page: page,
      pageSize: 20,
      totalPages: 2,
    );
  }
}

Future<({ProviderContainer container, _RecordingApi api})> _container() async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final api = _RecordingApi();
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      musicApiProvider.overrideWithValue(api),
    ],
  );
  addTearDown(container.dispose);
  return (container: container, api: api);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('默认只搜单曲，不会顺带发专辑/歌单请求', () async {
    final ctx = await _container();
    final notifier = ctx.container.read(searchControllerProvider.notifier);

    await notifier.search(keyword: '晴天');

    expect(ctx.api.songCalls, 1);
    expect(ctx.api.collectionCalls, isEmpty);
    final state = ctx.container.read(searchControllerProvider);
    expect(state.category, SearchCategory.song);
    expect(state.response?.list, isNotEmpty);
    expect(state.collections, isNull);
  });

  test('切到专辑才发请求，且用的是同一个关键词', () async {
    final ctx = await _container();
    final notifier = ctx.container.read(searchControllerProvider.notifier);
    await notifier.search(keyword: '晴天');

    notifier.setCategory(SearchCategory.album);
    // setCategory 内部 unawaited 触发搜索，等一拍。
    await Future<void>.delayed(Duration.zero);

    expect(ctx.api.collectionCalls, [SearchCategory.album]);
    expect(ctx.api.songCalls, 1, reason: '不该重发单曲搜索');
    final state = ctx.container.read(searchControllerProvider);
    expect(state.category, SearchCategory.album);
    expect(state.collections?.items, isNotEmpty);
  });

  test('切回单曲直接命中缓存，不再请求', () async {
    final ctx = await _container();
    final notifier = ctx.container.read(searchControllerProvider.notifier);
    await notifier.search(keyword: '晴天');
    notifier.setCategory(SearchCategory.playlist);
    await Future<void>.delayed(Duration.zero);
    expect(ctx.api.collectionCalls, [SearchCategory.playlist]);

    notifier.setCategory(SearchCategory.song);
    await Future<void>.delayed(Duration.zero);

    expect(ctx.api.songCalls, 1, reason: '切回来应命中缓存');
    expect(ctx.api.collectionCalls, [SearchCategory.playlist]);
    expect(
      ctx.container.read(searchControllerProvider).response?.list,
      isNotEmpty,
    );
  });

  test('分类翻页把页码带到集合请求', () async {
    final ctx = await _container();
    final notifier = ctx.container.read(searchControllerProvider.notifier);
    await notifier.search(keyword: '晴天');
    notifier.setCategory(SearchCategory.album);
    await Future<void>.delayed(Duration.zero);

    await notifier.search(keyword: '晴天', page: 2);
    expect(ctx.api.collectionPages, [1, 2]);
    expect(ctx.container.read(searchControllerProvider).collections?.page, 2);
  });

  test('没配网关时给出可读的原因，而不是空列表', () async {
    final ctx = await _container();
    ctx.api.failCollections = true;
    final notifier = ctx.container.read(searchControllerProvider.notifier);
    await notifier.search(keyword: '晴天');
    notifier.setCategory(SearchCategory.album);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    final state = ctx.container.read(searchControllerProvider);
    expect(state.collections, isNull);
    expect(state.error, contains('音乐网关'));
  });

  test('重置回发现页会把分类恢复成单曲', () async {
    final ctx = await _container();
    final notifier = ctx.container.read(searchControllerProvider.notifier);
    await notifier.search(keyword: '晴天');
    notifier.setCategory(SearchCategory.playlist);
    await Future<void>.delayed(Duration.zero);

    notifier.resetToDiscovery();
    expect(
      ctx.container.read(searchControllerProvider).category,
      SearchCategory.song,
    );
  });
}
