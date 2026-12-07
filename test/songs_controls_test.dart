import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/features/songs/songs_toolbar_state.dart';
import 'package:cy_shine_music/features/songs/widgets/library_action_strip.dart';
import 'package:cy_shine_music/features/songs/widgets/songs_sort_sheet.dart';

/// 操作条右侧的两个行尾动作：排序与批量。
/// 它们和「播放全部 / 随机」在同一条 48 高的操作条里，所以这里按控件单独锁。
void main() {
  testWidgets('排序是胶囊，批量是图标，两者都在操作条里', (tester) async {
    _useNarrowPhone(tester);
    var sortPressed = false;
    var batchPressed = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibraryActionStrip(
            count: 12,
            meta: '共 12 首',
            onPlayAll: () {},
            onShuffle: () {},
            buildActions: (compact) => [
              LibrarySortButton(
                mode: SongSortMode.title,
                ascending: true,
                showLabel: !compact,
                onPressed: () => sortPressed = true,
              ),
              LibrarySelectButton(
                active: false,
                onPressed: () => batchPressed = true,
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('12 首'), findsOneWidget);
    expect(find.byTooltip('排序：标题（升序）'), findsOneWidget);
    expect(find.byTooltip('批量操作'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('songs-sort-button')));
    await tester.tap(find.byKey(const ValueKey('songs-batch-button')));
    expect(sortPressed, isTrue);
    expect(batchPressed, isTrue);
  });

  testWidgets('批量条与操作条一样高，进出批量不跳版', (tester) async {
    _useNarrowPhone(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 343,
            child: LibraryBatchStrip(
              selectedCount: 3,
              allSelected: false,
              onToggleSelectAll: () {},
              onExit: () {},
            ),
          ),
        ),
      ),
    );

    final batch = tester.getSize(
      find.byKey(const ValueKey('library-batch-strip')),
    );
    expect(batch.height, LibraryActionStrip.height);
    expect(find.text('全选'), findsOneWidget);
    expect(find.text('已选 3 首'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
  });

  testWidgets('songs sorting is configured in a modal bottom sheet', (
    tester,
  ) async {
    _useNarrowPhone(tester);
    SongSortMode? selectedMode;
    bool? selectedAscending;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showSongsSortSheet(
                context: context,
                initialMode: SongSortMode.title,
                initialAscending: true,
                onChanged: (mode, ascending) {
                  selectedMode = mode;
                  selectedAscending = ascending;
                },
              ),
              child: const Text('打开排序'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开排序'));
    await tester.pumpAndSettle();
    expect(find.text('歌曲排序'), findsOneWidget);
    expect(find.text('标题'), findsOneWidget);
    expect(find.text('歌手'), findsOneWidget);
    expect(find.text('添加时间'), findsOneWidget);
    expect(find.text('升序'), findsOneWidget);
    expect(find.text('降序'), findsOneWidget);

    await tester.tap(find.text('添加时间'));
    await tester.pumpAndSettle();
    expect(selectedMode, SongSortMode.added);
    expect(selectedAscending, isFalse);

    await tester.tap(find.text('升序'));
    await tester.pumpAndSettle();
    expect(selectedMode, SongSortMode.added);
    expect(selectedAscending, isTrue);
  });
}

void _useNarrowPhone(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 800);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}
