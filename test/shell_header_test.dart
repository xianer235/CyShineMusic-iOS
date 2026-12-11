import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/features/shell/shell_route_utils.dart';
import 'package:cy_shine_music/features/shell/widgets/shell_header.dart';
import 'package:cy_shine_music/features/shell/widgets/toolbar_metrics.dart';

void main() {
  testWidgets('secondary section headers expose a back affordance', (
    tester,
  ) async {
    for (final entry in <String, String>{
      '/settings/sources': '音源管理',
      '/settings/equalizer': '均衡器',
      '/downloads': '下载中心',
      '/songs/search': '搜索本地歌曲',
      '/discover/leaderboards/kw': '排行榜',
      '/discover/browse': '浏览',
    }.entries) {
      await _pumpHeader(tester, entry.key);
      expect(find.text(entry.value), findsOneWidget);
      expect(find.byTooltip('返回上一页'), findsOneWidget);
      expect(find.bySemanticsLabel('下拉关闭页面'), findsOneWidget);
    }
  });

  // 本机 / NAS 库 / 离线是同一页面的三个视图：共用「歌曲」标题与同一排页签，
  // 不再各带一个返回箭头（返回本机这件事页签已经做了）。
  testWidgets('library tabs share one header without a back arrow', (
    tester,
  ) async {
    for (final location in <String>['/songs', '/nas', '/offline']) {
      await _pumpHeader(tester, location);
      expect(find.text('音乐库'), findsOneWidget, reason: location);
      expect(
        find.byKey(const ValueKey('library-scope-switch')),
        findsOneWidget,
        reason: location,
      );
      expect(find.byTooltip('返回上一页'), findsNothing, reason: location);
    }
  });

  testWidgets('tab roots do not show a back affordance', (tester) async {
    // 歌单现在也是顶层 tab，所以它不该再有返回箭头。
    for (final location in <String>['/', '/playlists', '/settings']) {
      await _pumpHeader(tester, location);
      expect(find.byTooltip('返回上一页'), findsNothing);
      expect(find.bySemanticsLabel('下拉关闭页面'), findsNothing);
    }
  });

  test('playlist detail routes own their immersive chrome', () {
    expect(isImmersivePlaylistDetailLocation('/playlists/example'), isTrue);
    expect(
      isImmersivePlaylistDetailLocation('/discover/playlists/kw/example'),
      isTrue,
    );
    expect(isImmersivePlaylistDetailLocation('/playlists/import'), isFalse);
    expect(isImmersivePlaylistDetailLocation('/songs'), isFalse);
  });

  testWidgets('playlist import retains its parent-navigation arrow', (
    tester,
  ) async {
    await _pumpHeader(tester, '/playlists/import');

    expect(find.text('导入歌单'), findsOneWidget);
    expect(find.byIcon(Icons.arrow_back_ios_new_rounded), findsOneWidget);
    expect(find.byTooltip('返回上一页'), findsOneWidget);
  });

  test('toolbar highlights logical parent sections for child routes', () {
    expect(toolbarIndexFor('/settings/sources'), 4);
    expect(toolbarIndexFor('/songs/search'), 1);
    expect(toolbarIndexFor('/playlists/example'), 2);
  });

  // 浏览页与它下面的分类、详情都属于「发现」这一栏。
  test('online browsing routes belong to the discovery section', () {
    for (final location in [
      '/discover/browse',
      '/discover/category?source=netease&id=1&name=%E6%B5%81%E8%A1%8C',
      '/discover/playlists/kw/1',
      '/discover/album/kw/1',
    ]) {
      expect(
        shellSectionFor(location),
        ShellSection.discovery,
        reason: location,
      );
      expect(toolbarIndexFor(location), 0, reason: location);
    }
    // 旧网关路径在重定向瞬间兜底回发现区，不能闪一下「音乐库」。
    expect(shellSectionFor('/gateway'), ShellSection.discovery);
  });

  // 回归：这几条路由曾经漏在"歌曲"tab的清单外，进页面时高亮掉到"发现"。
  test('library-area routes all resolve to the music library section', () {
    for (final location in [
      '/songs',
      '/songs/search',
      '/downloads',
      '/nas',
      '/nas/collections',
      '/nas/collections/abc',
      '/gateway/downloads',
      '/offline',
    ]) {
      expect(
        shellSectionFor(location),
        ShellSection.library,
        reason: '$location 应归属音乐库区',
      );
      expect(toolbarIndexFor(location), 1, reason: '$location 的高亮下标应为 1');
    }

    // 歌单现在是独立一栏：歌曲管位置，歌单管用途。
    for (final location in [
      '/playlists',
      '/playlists/example',
      '/playlists/import',
      '/favorites',
    ]) {
      expect(
        shellSectionFor(location),
        ShellSection.playlists,
        reason: '$location 应归属歌单区',
      );
      expect(toolbarIndexFor(location), 2, reason: '$location 的高亮下标应为 2');
    }
  });

  test('other sections keep their own index', () {
    expect(shellSectionFor('/'), ShellSection.discovery);
    expect(shellSectionFor('/discover/playlists/x'), ShellSection.discovery);
    expect(shellSectionFor('/player'), ShellSection.player);
    expect(shellSectionFor('/settings'), ShellSection.settings);
    expect(shellSectionFor('/debug'), ShellSection.settings);
    // 逻辑下标里播放页占 3 号位，但它不是 tab，分支序号由 branchIndexFor 减 1。
    expect(toolbarIndexFor('/player'), 3);
    expect(toolbarIndexFor('/settings'), 4);
    expect(branchIndexFor(toolbarIndexFor('/settings')), 3);
    expect(branchIndexFor(toolbarIndexFor('/playlists')), 2);
    expect(toolbarIndexFor('/'), 0);
  });
}

Future<void> _pumpHeader(
  WidgetTester tester,
  String location, {
  List<Override> overrides = const [],
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        ...overrides,
      ],
      child: MaterialApp(
        home: Scaffold(
          body: ShellHeader(
            location: location,
            playlistBackLocation: '/playlists',
          ),
        ),
      ),
    ),
  );
}
