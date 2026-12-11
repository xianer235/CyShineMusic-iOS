import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/features/shell/shell_back_target.dart';

void main() {
  group('shellBackLocationFor', () {
    const cases = <String, String?>{
      // 顶层 tab 不提供收起。
      '/': null,
      '/songs': null,
      '/playlists': null,
      '/settings': null,
      // 发现区。
      '/discover/playlists/kw/123': '/',
      '/discover/leaderboards/kw': '/',
      '/discover/leaderboards/kw/456': '/discover/leaderboards/kw',
      // 歌单：详情跟随打开它的那一栏（默认参数是歌曲页）。
      '/playlists/night': '/songs',
      '/playlists/import': '/songs',
      // 歌曲分支。
      '/songs/search': '/songs',
      '/favorites': '/playlists',
      '/downloads': '/songs',
      '/history': '/songs',
      '/offline': '/songs',
      // NAS。
      '/nas': '/songs',
      '/nas/collections': '/nas',
      '/nas/collections/7': '/nas/collections',
      // 探索全网。
      '/gateway': '/songs',
      '/gateway/downloads': '/gateway',
      '/gateway/playlist?source=kw&id=1': '/gateway',
      '/gateway/toplist?source=kw&id=1': '/gateway',
      // 设置。
      '/settings/sources': '/settings',
      '/settings/gateway': '/settings',
      '/settings/webdav': '/settings',
      '/settings/equalizer': '/settings',
      '/debug': '/settings',
    };

    cases.forEach((location, expected) {
      test('$location 退到 $expected', () {
        expect(shellBackLocationFor(location), expected);
      });
    });

    test('导入歌单跟随打开它时的来源页', () {
      expect(
        shellBackLocationFor(
          '/playlists/import',
          playlistBackLocation: '/playlists',
        ),
        '/playlists',
      );
      expect(
        shellBackLocationFor(
          '/playlists/night',
          playlistBackLocation: '/playlists',
        ),
        '/playlists',
      );
    });
  });

  group('PageDismissRegistry', () {
    test('只在时间窗口内、且位置一致时跳过退场动画', () {
      PageDismissRegistry.mark('/playlists/night');
      expect(PageDismissRegistry.peek('/playlists/night'), isTrue);
      expect(PageDismissRegistry.peek('/playlists/other'), isFalse);
      PageDismissRegistry.clear();
      expect(PageDismissRegistry.peek('/playlists/night'), isFalse);
    });
  });
}
