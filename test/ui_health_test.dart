import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/core/services/ui_health.dart';

void main() {
  test('掉帧记录包含帧数、最差一帧、构建与绘制耗时、所在页面', () {
    final line = UiHealth.describe(
      frames: 7,
      worst: const Duration(milliseconds: 48),
      worstBuild: const Duration(milliseconds: 31),
      worstRaster: const Duration(milliseconds: 17),
      route: '/songs',
    );

    expect(line, contains('frames=7'));
    expect(line, contains('worstMs=48'));
    expect(line, contains('buildMs=31'));
    expect(line, contains('rasterMs=17'));
    expect(line, contains('route=/songs'));
  });

  test('没有路由信息时不写 empty，落 unknown', () {
    final line = UiHealth.describe(
      frames: 1,
      worst: const Duration(milliseconds: 40),
      worstBuild: Duration.zero,
      worstRaster: Duration.zero,
    );
    expect(line, contains('route=unknown'));
  });
}
