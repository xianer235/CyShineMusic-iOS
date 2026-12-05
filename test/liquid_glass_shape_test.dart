import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/core/ui/liquid_glass.dart';

void main() {
  Future<void> pumpSurface(
    WidgetTester tester, {
    required double width,
    required double height,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                height: height,
                child: LiquidGlassSurface(
                  borderRadius: BorderRadius.circular(999),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('胶囊圆角取半高，不会被画成椭圆', (tester) async {
    await pumpSurface(tester, width: 360, height: 60);

    final glass = tester.widget<AdaptiveGlass>(find.byType(AdaptiveGlass));
    // 原来这里给的是 LiquidOval（OvalBorder）：宽高不等就成了一个大椭圆。
    expect(glass.shape, isA<LiquidRoundedSuperellipse>());
    expect((glass.shape as LiquidRoundedSuperellipse).borderRadius, 30);
  });

  testWidgets('合并态变矮后圆角跟着变，仍是胶囊', (tester) async {
    await pumpSurface(tester, width: 200, height: 44);

    final glass = tester.widget<AdaptiveGlass>(find.byType(AdaptiveGlass));
    expect((glass.shape as LiquidRoundedSuperellipse).borderRadius, 22);
  });

  testWidgets('玻璃走完整着色器而不是轻量磨砂', (tester) async {
    await pumpSurface(tester, width: 360, height: 60);

    final glass = tester.widget<AdaptiveGlass>(find.byType(AdaptiveGlass));
    expect(glass.quality, GlassQuality.premium);
    // 参数用对齐原生 iOS 26 的校准预设，不是随手填的。
    expect(glass.settings.frost, greaterThan(0));
    expect(glass.settings.rimLight, greaterThan(0));
  });

  testWidgets('系统减弱动态效果时退回实心，不渲染玻璃', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 360,
                  height: 60,
                  child: LiquidGlassSurface(
                    borderRadius: BorderRadius.circular(999),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(AdaptiveGlass), findsNothing);
  });
}
