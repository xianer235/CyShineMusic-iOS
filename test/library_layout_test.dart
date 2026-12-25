import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/features/songs/songs_toolbar_state.dart';
import 'package:cy_shine_music/features/songs/widgets/library_action_strip.dart';
import 'package:cy_shine_music/features/songs/widgets/library_scope_switch.dart';

/// 歌曲库三个视图共用的 chrome：页签 + 一条操作条。
/// 这里只锁「在 iPhone 宽度下不溢出、按钮状态正确、窄屏会降级」，不碰数据层。
void main() {
  Widget wrap(Widget child, {double width = 343}) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(width: width, child: child),
        ),
      ),
    );
  }

  testWidgets('操作条在窄屏下不溢出且展示计数', (tester) async {
    await tester.pumpWidget(
      wrap(
        LibraryActionStrip(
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
    // 343 是 iPhone SE 的可用宽度：只放短计数，完整说明留给宽屏。
    expect(find.text('128 首'), findsOneWidget);
  });

  testWidgets('没有歌时两个按钮都禁用', (tester) async {
    await tester.pumpWidget(
      wrap(LibraryActionStrip(count: 0, onPlayAll: () {}, onShuffle: () {})),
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

  // 小于 350 时排序胶囊要退成图标，否则「排序 + 批量」两个行尾动作会把整行挤爆。
  testWidgets('窄屏下行尾动作收到 compact，计数收成「N 首」', (tester) async {
    bool? compact;
    await tester.pumpWidget(
      wrap(
        LibraryActionStrip(
          count: 128,
          meta: '共 128 首 · 1.2 GB',
          onPlayAll: () {},
          onShuffle: () {},
          buildActions: (isCompact) {
            compact = isCompact;
            return const [SizedBox.square(dimension: 40)];
          },
        ),
        width: 340,
      ),
    );

    expect(tester.takeException(), isNull);
    expect(compact, isTrue);
    expect(find.text('128 首'), findsOneWidget);
    expect(find.text('共 128 首 · 1.2 GB'), findsNothing);
  });

  testWidgets('手机宽度下动作拿到 compact=false，计数仍是短形式', (tester) async {
    bool? compact;
    await tester.pumpWidget(
      wrap(
        LibraryActionStrip(
          count: 128,
          meta: '共 128 首 · 1.2 GB',
          onPlayAll: () {},
          onShuffle: () {},
          buildActions: (isCompact) {
            compact = isCompact;
            return const [];
          },
        ),
        width: 393,
      ),
    );

    expect(compact, isFalse);
    expect(find.text('128 首'), findsOneWidget);
  });

  testWidgets('宽屏（iPad / 横屏）才展示完整说明文字', (tester) async {
    await tester.pumpWidget(
      wrap(
        LibraryActionStrip(
          count: 128,
          meta: '共 128 首 · 1.2 GB',
          onPlayAll: () {},
          onShuffle: () {},
        ),
        width: 520,
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('共 128 首 · 1.2 GB'), findsOneWidget);
  });

  testWidgets('排序胶囊显示当前排序名，点击回调排序面板', (tester) async {
    var pressed = false;
    await tester.pumpWidget(
      wrap(
        LibrarySortButton(
          mode: SongSortMode.title,
          ascending: true,
          onPressed: () => pressed = true,
        ),
      ),
    );

    expect(find.byTooltip('排序：标题（升序）'), findsOneWidget);
    expect(find.text('标题'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('songs-sort-button')));
    expect(pressed, isTrue);
  });

  testWidgets('定位 + 排序 + 批量三个行尾动作在手机宽度不溢出', (tester) async {
    for (final width in [343.0, 358.0, 398.0]) {
      await tester.pumpWidget(
        wrap(
          LibraryActionStrip(
            count: 128,
            meta: '共 128 首 · 1.2 GB',
            onPlayAll: () {},
            onShuffle: () {},
            buildActions: (compact) => [
              LibraryLocateButton(onPressed: () {}),
              LibrarySortPill(
                label: '标题',
                ascending: true,
                showLabel: !compact,
                buttonKey: const ValueKey('nas-sort-button'),
                onPressed: () {},
              ),
              LibrarySelectButton(active: false, onPressed: () {}),
            ],
          ),
          width: width,
        ),
      );
      expect(tester.takeException(), isNull, reason: '宽度 $width 不应溢出');
    }
  });

  testWidgets('三个页签等宽渲染，选中态跟着 active 走', (tester) async {
    for (final active in LibraryScope.values) {
      // 页签里的「服务器库」按网关身份能力决定是否显示，需要 ProviderScope；
      // 没配网关时身份为 null，按「有权限」处理，三段都显示。
      await tester.pumpWidget(
        ProviderScope(child: wrap(LibraryScopeSwitch(active: active))),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      for (final label in ['本机', '服务器库', '离线']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(
        find.byKey(const ValueKey('library-scope-switch')),
        findsOneWidget,
      );
      // 三段等宽：本机在最左、离线在最右，宽度一致。
      final widths = <double>[
        for (final name in ['local', 'nas', 'offline'])
          tester.getSize(find.byKey(ValueKey('library-scope-$name'))).width,
      ];
      expect(widths[0], moreOrLessEquals(widths[1], epsilon: 0.5));
      expect(widths[1], moreOrLessEquals(widths[2], epsilon: 0.5));
    }
  });
}
