import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/features/shell/page_dismiss_controller.dart';
import 'package:cy_shine_music/features/shell/page_dismiss_scope.dart';

void main() {
  late PageDismissController controller;
  late int dismissCount;
  late bool lastFromDrag;

  setUp(() {
    dismissCount = 0;
    lastFromDrag = false;
  });

  PageDismissController buildController(WidgetTester tester) {
    controller = PageDismissController(
      vsync: const TestVSync(),
      onDismiss: ({required bool fromDrag}) async {
        dismissCount++;
        lastFromDrag = fromDrag;
      },
    );
    controller.prepare(600);
    addTearDown(controller.dispose);
    return controller;
  }

  Widget harness({Widget? list}) {
    return MaterialApp(
      home: PageDismissScope(
        controller: controller,
        child: Scaffold(
          body: Column(
            children: [
              PageDismissDragArea(
                child: SizedBox(
                  height: 96,
                  width: double.infinity,
                  child: Center(child: PageDragHandle()),
                ),
              ),
              Expanded(
                child:
                    list ??
                    const SizedBox.expand(child: ColoredBox(color: Colors.grey)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  testWidgets('向下拖过阈值会关闭页面，且标记为拖动触发', (tester) async {
    buildController(tester);
    await tester.pumpWidget(harness());

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PageDragHandle)),
    );
    await gesture.moveBy(const Offset(0, 40));
    await tester.pump();
    expect(controller.offset, greaterThan(0));
    await gesture.moveBy(const Offset(0, 160));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(dismissCount, 1);
    expect(lastFromDrag, isTrue);
  });

  testWidgets('拖不到 1/4 屏高就松手会回弹，不再一碰就走', (tester) async {
    buildController(tester);
    await tester.pumpWidget(harness());

    // 视口 600，阈值 156；120 是过去会误判关闭的距离。
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PageDragHandle)),
    );
    await gesture.moveBy(const Offset(0, 120));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(dismissCount, 0);
    expect(controller.offset, 0);
  });

  testWidgets('轻扫一小段会回弹，不关闭', (tester) async {
    buildController(tester);
    await tester.pumpWidget(harness());

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PageDragHandle)),
    );
    await gesture.moveBy(const Offset(0, 24));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(dismissCount, 0);
    expect(controller.offset, 0);
  });

  testWidgets('向上拖不会触发关闭，手势留给列表滚动', (tester) async {
    buildController(tester);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      harness(
        list: ListView.builder(
          controller: scroll,
          itemCount: 30,
          itemBuilder: (context, index) => SizedBox(
            height: 80,
            child: Text('第 $index 行'),
          ),
        ),
      ),
    );

    // 头图只有 96 高，单独向上拖没有可滚动的内容；把拖拽区放进列表里才
    // 能验证「向上 = 列表滚动」。
    await tester.pumpWidget(
      MaterialApp(
        home: PageDismissScope(
          controller: controller,
          child: Scaffold(
            body: ListView.builder(
              controller: scroll,
              itemCount: 30,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return PageDismissDragArea(
                    child: SizedBox(
                      height: 120,
                      child: Center(child: PageDragHandle()),
                    ),
                  );
                }
                return SizedBox(height: 80, child: Text('第 $index 行'));
              },
            ),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PageDragHandle)),
    );
    await gesture.moveBy(const Offset(0, -60));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -120));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(dismissCount, 0);
    expect(scroll.offset, greaterThan(0));
  });

  testWidgets('返回箭头走「非拖动」路径，保留转场动画', (tester) async {
    buildController(tester);
    await tester.pumpWidget(harness());

    PageDismissScope.dismiss(
      tester.element(find.byType(PageDragHandle)),
    );
    await tester.pumpAndSettle();

    expect(dismissCount, 1);
    expect(lastFromDrag, isFalse);
  });
}
