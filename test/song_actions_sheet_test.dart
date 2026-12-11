import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/features/downloads/download_history_entry.dart';
import 'package:cy_shine_music/features/songs/widgets/song_actions_sheet.dart';
import 'package:cy_shine_music/features/songs/widgets/song_row.dart';

void main() {
  testWidgets('song actions sheet runs each action without a second level', (
    tester,
  ) async {
    var play = 0;
    var addNext = 0;
    var addToQueue = 0;
    var addToPlaylist = 0;
    var remove = 0;
    var playlistMode = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showSongActionsSheet(
                  context,
                  title: '七里香',
                  subtitle: '周杰伦 · 七里香',
                  playlistMode: playlistMode,
                  onPlay: () => play++,
                  onAddNext: () => addNext++,
                  onAddToQueue: () => addToQueue++,
                  onAddToPlaylist: () => addToPlaylist++,
                  onRemove: () => remove++,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('song-actions-sheet')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('song-action-add-to-playlist')));
    await tester.pumpAndSettle();
    expect(addToPlaylist, 1);
    expect(play, 0);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('song-action-add-next')));
    await tester.pumpAndSettle();
    expect(addNext, 1);
    expect(remove, 0);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('song-action-add-to-queue')));
    await tester.pumpAndSettle();
    expect(addToQueue, 1);

    // 歌单视图里没有「添加到歌单」，删除文案变成「从歌单移除」。
    playlistMode = true;
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('song-action-add-to-playlist')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('song-action-add-to-queue')),
      findsOneWidget,
    );
    expect(find.text('从歌单移除'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('song-action-remove')));
    await tester.pumpAndSettle();
    expect(remove, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('server library overrides the destructive wording', (
    tester,
  ) async {
    var removed = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showSongActionsSheet(
                  context,
                  title: '七里香',
                  subtitle: '周杰伦 · 服务器库',
                  playlistMode: false,
                  downloadedToPhone: true,
                  onPlay: () {},
                  onAddNext: () {},
                  onAddToQueue: () {},
                  onDownloadToPhone: () {},
                  removeLabel: '从服务器库删除',
                  removeHint: '删除磁盘上的文件，不可恢复',
                  onRemove: () => removed++,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // 服务器库删的是磁盘上的原文件，必须写明后果，不能沿用「删除歌曲」。
    expect(find.text('从服务器库删除'), findsOneWidget);
    expect(find.text('删除磁盘上的文件，不可恢复'), findsOneWidget);
    expect(find.text('删除歌曲'), findsNothing);
    // 已下载过就不要继续暗示「点了才开始下载」。
    expect(find.text('已下载到手机'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('song-action-remove')));
    await tester.pumpAndSettle();
    expect(removed, 1);
  });

  testWidgets('long press on a song row opens the actions menu', (tester) async {    final entry = DownloadHistoryEntry(
      id: 'song-1',
      musicId: 'local-1',
      name: '七里香',
      singer: '周杰伦',
      albumName: '七里香',
      sourceCode: 'local',
      qualityCode: '320k',
      status: DownloadHistoryStatus.completed,
      createdAt: DateTime.utc(2026, 1, 1),
    );
    var longPressed = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SongRow(
            entry: entry,
            artworkVersion: null,
            playing: false,
            batchMode: false,
            selected: false,
            onToggleSelected: () {},
            onAddNext: () {},
            onAddToQueue: () {},
            onAddToPlaylist: () {},
            onPlay: () {},
            onDelete: () {},
            onLongPress: () => longPressed++,
          ),
        ),
      ),
    );

    await tester.longPress(find.text('七里香'));
    await tester.pumpAndSettle();
    expect(longPressed, 1);
    expect(tester.takeException(), isNull);
  });
}
