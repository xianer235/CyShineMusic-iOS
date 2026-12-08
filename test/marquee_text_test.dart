import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/core/ui/marquee_text.dart';

/// 跑马灯：短文本必须**静止**（别让整条播放条一直在动），长文本才滚。
void main() {
  const style = TextStyle(fontSize: 10.5, height: 1.2);

  Future<void> pump(
    WidgetTester tester, {
    required String text,
    double width = 120,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: width,
              child: MarqueeText(text: text, style: style),
            ),
          ),
        ),
      ),
    );
    // 有滚动动画时不能 pumpAndSettle（永远不收敛），只推进几帧。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  testWidgets('放得下时不滚动，只有一份文本', (tester) async {
    await pump(tester, text: '短句');
    // 滚动模式会渲染两份文本做接缝，所以「只有一份」就说明走的是静止分支。
    expect(find.text('短句'), findsOneWidget);
  });

  testWidgets('放不下时进入滚动，渲染两份文本用于接缝', (tester) async {
    await pump(tester, text: '这一句歌词特别特别长，长到一行根本放不下要滚起来才看得全');
    expect(find.text('这一句歌词特别特别长，长到一行根本放不下要滚起来才看得全'), findsNWidgets(2));
  });

  testWidgets('换到短句后立刻回到静止', (tester) async {
    await pump(tester, text: '这一句歌词特别特别长，长到一行根本放不下要滚起来才看得全');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 120,
              child: MarqueeText(text: '短了', style: style),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('短了'), findsOneWidget);
  });
}
