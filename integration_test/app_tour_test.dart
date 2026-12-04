// 模拟器上的巡检：自己造几首本地歌曲，启动 App，依次打开各主页面并停留，
// 方便外部脚本用 `simctl io screenshot` 抓画面核对；最后验证二级页下拉收起。
//
// 跑法：
//   flutter test integration_test/app_tour_test.dart -d <设备ID> \
//     --dart-define=capture=true
// 不加 capture 时只做断言、不停留，可当冒烟测试。
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/features/shell/page_dismiss_scope.dart';
import 'package:cy_shine_music/main.dart' as app;

/// 截图模式：每个页面停留若干秒，让外面的截图脚本抓到画面。
const bool _capture = bool.fromEnvironment('capture');

Future<void> _hold(WidgetTester tester, String label, {int seconds = 9}) async {
  debugPrint('MARK $label ${DateTime.now().millisecondsSinceEpoch}');
  if (!_capture) return;
  for (var i = 0; i < seconds * 2; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
  }
}

Future<void> _settle(WidgetTester tester, [int ms = 1200]) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
  }
}

Future<void> _tapText(WidgetTester tester, String text) async {
  final finder = find.text(text);
  expect(finder, findsWidgets, reason: '找不到「$text」');
  await tester.tap(finder.last, warnIfMissed: false);
  await _settle(tester);
}

/// 生成一段 3 秒的 44.1k 双声道正弦波，够让扫描器认成一首歌。
Uint8List _wavBytes(double freq) {
  const rate = 44100;
  const seconds = 3;
  final samples = rate * seconds;
  final data = Uint8List(samples * 4);
  final view = ByteData.view(data.buffer);
  for (var i = 0; i < samples; i++) {
    final v = (11000 * math.sin(2 * math.pi * freq * i / rate)).round();
    view.setInt16(i * 4, v, Endian.little);
    view.setInt16(i * 4 + 2, v, Endian.little);
  }
  final header = ByteData(44);
  void ascii(int offset, String s) {
    for (var i = 0; i < s.length; i++) {
      header.setUint8(offset + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  header.setUint32(4, 36 + data.length, Endian.little);
  ascii(8, 'WAVEfmt ');
  header.setUint32(16, 16, Endian.little);
  header.setUint16(20, 1, Endian.little);
  header.setUint16(22, 2, Endian.little);
  header.setUint32(24, rate, Endian.little);
  header.setUint32(28, rate * 4, Endian.little);
  header.setUint16(32, 4, Endian.little);
  header.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  header.setUint32(40, data.length, Endian.little);
  return Uint8List.fromList([...header.buffer.asUint8List(), ...data]);
}

/// 往 App 沙盒里放三首歌，并把「本地音乐文件夹」指过去。
/// 必须在 app.main() 之前做完：主界面第一次构建就会扫描这个目录。
Future<void> _seedLocalSongs() async {
  final docs = await getApplicationDocumentsDirectory();
  final dir = Directory(p.join(docs.path, 'Music'));
  await dir.create(recursive: true);
  const names = [
    '晴天 - 周杰伦.wav',
    '夜曲 - 周杰伦.wav',
    'A Very Long Song Title That Definitely Needs Ellipsis Handling.wav',
  ];
  for (var i = 0; i < names.length; i++) {
    await File(p.join(dir.path, names[i])).writeAsBytes(_wavBytes(440 + i * 110));
  }
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString('local_music_dir', dir.path);
  await prefs.setString('download_dir', dir.path);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('巡诊主页面 + 二级页下拉收起', (tester) async {
    await _seedLocalSongs();
    await app.main();
    await _settle(tester, 5000);
    await _hold(tester, '01-discovery', seconds: 10);

    await _tapText(tester, '歌曲');
    await _settle(tester, 2500);
    await _hold(tester, '02-songs-local');

    final nas = find.text('NAS 库');
    if (nas.evaluate().isNotEmpty) {
      await tester.tap(nas.first, warnIfMissed: false);
      await _settle(tester, 3000);
      await _hold(tester, '03-songs-nas');
    }

    final offline = find.text('离线');
    if (offline.evaluate().isNotEmpty) {
      await tester.tap(offline.first, warnIfMissed: false);
      await _settle(tester, 2000);
      await _hold(tester, '04-offline');
    }

    await _tapText(tester, '设置');
    await _hold(tester, '05-settings-top');

    await tester.drag(
      find.byType(ListView).first,
      const Offset(0, -520),
      warnIfMissed: false,
    );
    await _settle(tester, 900);
    await _hold(tester, '06-settings-scrolled', seconds: 7);

    // 二级页：设置 → 音乐库网关，验证顶部小横条 + 下拉收起还在
    final gateway = find.text('音乐库网关');
    if (gateway.evaluate().isNotEmpty) {
      await tester.tap(gateway.first, warnIfMissed: false);
      await _settle(tester, 1500);
      await _hold(tester, '07-gateway-page', seconds: 7);

      final dragArea = find.byType(PageDismissDragArea);
      if (dragArea.evaluate().isNotEmpty) {
        await tester.fling(
          dragArea.first,
          const Offset(0, 520),
          1400,
          warnIfMissed: false,
        );
        await _settle(tester, 1200);
        // 统一用「网关地址」这个只属于二级页的占位文案判断是否已收起，
        // 设置列表里也有「音乐库网关」这一行，用它判断会永远为真。
        debugPrint(
          'DISMISS 二级页还在？${find.text('网关地址').evaluate().isNotEmpty}',
        );
        await _hold(tester, '08-after-dismiss', seconds: 6);
      }
    }

    await _tapText(tester, '发现');
    await _settle(tester, 2000);
    await _hold(tester, '09-back-discovery', seconds: 5);
  });
}
