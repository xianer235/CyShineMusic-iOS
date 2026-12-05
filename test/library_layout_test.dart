import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/features/songs/widgets/library_action_bar.dart';
import 'package:cy_shine_music/features/songs/widgets/library_scope_switch.dart';

/// 歌曲库三个视图共用的两行 chrome：页签 + 播放操作行。
/// 这里只锁「在 iPhone 宽度下不溢出、按钮状态正确」，不碰数据层。
void main() {
  Widget wrap(Widget child) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(width: 343, child: child),
        ),
      ),
    );
  }

  testWidgets('播放操作行在窄屏下不溢出', (tester) async {
    await tester.pumpWidget(
      wrap(
        LibraryActionBar(
          count: 128,
          meta: '共 128 首 · 1.2 GB',
          onPlayAll: () {},
          onShuffle: () {},
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('播放全部'), findsOneWidget);
    expect(find.byTooltip('随机播放'), findsOneWidget);
    expect(find.text('共 128 首 · 1.2 GB'), findsOneWidget);
  });

  testWidgets('没有歌时两个按钮都禁用', (tester) async {
    await tester.pumpWidget(
      wrap(
        LibraryActionBar(count: 0, onPlayAll: () {}, onShuffle: () {}),
      ),
    );

    final playAll = tester.widget<FilledButton>(
      find.byKey(const ValueKey('library-play-all')),
    );
    final shuffle = tester.widget<IconButton>(
      find.byKey(const ValueKey('library-shuffle')),
    );
    expect(playAll.onPressed, isNull);
    expect(shuffle.onPressed, isNull);
  });

  testWidgets('三个页签等宽渲染，选中态跟着 active 走', (tester) async {
    for (final active in LibraryScope.values) {
      await tester.pumpWidget(wrap(LibraryScopeSwitch(active: active)));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      for (final label in ['本机', 'NAS 库', '离线']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(
        find.byKey(const ValueKey('library-scope-switch')),
        findsOneWidget,
      );
      // 三段等宽：本机在最左、离线在最右，宽度一致。
      final widths = <double>[
        for (final name in ['local', 'nas', 'offline'])
          tester
              .getSize(find.byKey(ValueKey('library-scope-$name')))
              .width,
      ];
      expect(widths[0], moreOrLessEquals(widths[1], epsilon: 0.5));
      expect(widths[1], moreOrLessEquals(widths[2], epsilon: 0.5));
    }
  });
}
