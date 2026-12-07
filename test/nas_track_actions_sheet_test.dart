import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/features/nas/widgets/nas_track_actions_sheet.dart';

void main() {
  testWidgets('长按面板：删除项单独标红并回传 delete', (tester) async {
    var played = false;
    var downloaded = false;
    var deleted = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => showNasTrackActionsSheet(
                  context,
                  title: '七里香',
                  subtitle: '周杰伦 · 七里香',
                  savedOffline: false,
                  onPlay: () => played = true,
                  onDownload: () => downloaded = true,
                  onDelete: () => deleted = true,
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

    expect(find.text('七里香'), findsOneWidget);
    expect(find.text('从 NAS 删除'), findsOneWidget);
    // 危险操作必须写明后果，避免和「从列表移除」混淆。
    expect(find.text('删除磁盘上的文件，不可恢复'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('nas-action-delete')));
    await tester.pumpAndSettle();

    expect(deleted, isTrue);
    expect(played, isFalse);
    expect(downloaded, isFalse);
  });

  testWidgets('长按面板：播放与下载各自回传，不会误触删除', (tester) async {
    var played = false;
    var downloaded = false;
    var deleted = false;

    Future<void> open() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () => showNasTrackActionsSheet(
                    context,
                    title: '晴天',
                    subtitle: '周杰伦',
                    savedOffline: true,
                    onPlay: () => played = true,
                    onDownload: () => downloaded = true,
                    onDelete: () => deleted = true,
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
    }

    await open();
    // 已离线时按钮要说明当前状态，而不是继续写「存到手机」。
    expect(find.text('已存到手机（点一下重下）'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('nas-action-play')));
    await tester.pumpAndSettle();
    expect(played, isTrue);
    expect(deleted, isFalse);

    await open();
    await tester.tap(find.byKey(const ValueKey('nas-action-download')));
    await tester.pumpAndSettle();
    expect(downloaded, isTrue);
    expect(deleted, isFalse);
  });
}
