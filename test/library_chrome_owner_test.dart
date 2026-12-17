import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/features/songs/widgets/library_chrome.dart';
import 'package:cy_shine_music/features/songs/widgets/library_scope_switch.dart';

void main() {
  test('同一份动作换个页面 State 登记时必须视为变化', () {
    final first = Object();
    final second = Object();
    final a = LibraryChromeActions(owner: first, scope: LibraryScope.local);
    final b = LibraryChromeActions(owner: first, scope: LibraryScope.local);
    final rebuilt = LibraryChromeActions(
      owner: second,
      scope: LibraryScope.local,
    );

    // 同一次 build 内的重复登记可以跳过。
    expect(a.sameAs(b), isTrue);
    // 页面关闭再回来（State 换了新对象）不能跳过，否则顶栏仍持有旧 State
    // 的闭包，点放大镜 / ⋮ 没有任何反应。
    expect(a.sameAs(rebuilt), isFalse);
  });
}
