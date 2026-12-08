import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/api/music_api.dart';
import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/models/search_category.dart';
import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/features/search/search_controller.dart';
import 'package:cy_shine_music/features/search/widgets/search_category_tabs.dart';
import 'package:cy_shine_music/theme/app_theme.dart';

class _CountingApi extends MusicApi {
  int collectionCalls = 0;

  @override
  Future<GatewayCollectionPage> searchCollections({
    required String keyword,
    required dynamic source,
    required dynamic category,
    int page = 1,
  }) async {
    collectionCalls++;
    return GatewayCollectionPage.empty;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('分类控件默认选中单曲，点专辑才切换分类并发请求', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = _CountingApi();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        musicApiProvider.overrideWithValue(api),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: SearchCategoryTabs()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      container.read(searchControllerProvider).category,
      SearchCategory.song,
    );
    expect(find.text('单曲'), findsOneWidget);
    expect(find.text('专辑'), findsOneWidget);
    expect(find.text('歌单'), findsOneWidget);

    // 没有关键词时只切分类，不发请求——避免空搜索打上游。
    await tester.tap(find.text('专辑'));
    await tester.pumpAndSettle();

    expect(
      container.read(searchControllerProvider).category,
      SearchCategory.album,
    );
    expect(api.collectionCalls, 0);

    // 默认分类已经是专辑，此时搜索会按专辑去要数据。
    await container
        .read(searchControllerProvider.notifier)
        .search(keyword: '晴天');
    await tester.pumpAndSettle();
    expect(api.collectionCalls, 1);

    // 再切歌单：关键词还在，应该立刻按新分类重搜一次。
    await tester.tap(find.text('歌单'));
    await tester.pumpAndSettle();

    expect(
      container.read(searchControllerProvider).category,
      SearchCategory.playlist,
    );
    expect(api.collectionCalls, 2);
  });
}
