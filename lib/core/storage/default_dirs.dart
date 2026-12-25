import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'base_url.dart';

/// iOS 默认下载目录在 App 沙盒 `Documents` 下的子目录名。
///
/// iOS 应用只能写自己的沙盒，`/storage/emulated/0/...` 这类安卓公共存储路径
/// 在 iOS 上根本不存在（会被当成相对/非法路径写不进去，下载只能退到兜底目录）。
/// 真正能被用户看到、能放歌的地方是 `Documents` —— 配合 `Info.plist` 的
/// `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace`，它在「文件」App
/// 里显示为「我的 iPhone → 栖弦」。
///
/// 子目录名沿用 `CyShineMusic`：与下载服务写不进目标目录时的兜底目录
/// （`Documents/CyShineMusic`）一致，老用户已经下好的歌不需要挪位置。
const String kIosDownloadSubdir = 'CyShineMusic';

/// 按平台解析默认下载目录；iOS 上同时确保目录存在（方便「文件」App 里直接放歌，
/// 也让首次打开「本地音乐」扫描时目录是真实存在的）。
Future<String> resolveDefaultDownloadDir() async {
  if (!Platform.isIOS) return kDefaultDownloadDir;
  final docs = await getApplicationDocumentsDirectory();
  final dir = Directory(p.join(docs.path, kIosDownloadSubdir));
  try {
    if (!dir.existsSync()) dir.createSync(recursive: true);
  } catch (_) {
    // 建目录失败不影响默认路径展示，真正下载时 download_service 还会再建一次。
  }
  return dir.path;
}

final RegExp _documentsTail = RegExp(r'/Documents/([^/]+)$');

/// 把 prefs 里存的目录校正成当前平台能用的值。
///
/// - 空值 → 平台默认目录。
/// - iOS（平台默认不是 `/storage/...`）：
///   - 仍存着安卓的 `/storage/...`（旧版默认值 / 旧版「恢复默认」写进去的）→ 平台默认；
///   - 存的是任意沙盒容器下的 `.../Documents/<默认子目录>`（重装/迁移后容器 UUID
///     会变，旧的绝对路径会失效）→ 当前的平台默认。
/// - 其余（用户自己选过的目录、安卓平台）原样保留。
String resolveStoredDirectory(String? stored, String platformDefault) {
  final value = stored?.trim() ?? '';
  if (value.isEmpty) return platformDefault;
  if (!platformDefault.startsWith('/storage/')) {
    if (value.startsWith('/storage/')) return platformDefault;
    final storedTail = _documentsTail.firstMatch(value)?.group(1);
    final defaultTail = _documentsTail.firstMatch(platformDefault)?.group(1);
    if (storedTail != null &&
        defaultTail != null &&
        storedTail == defaultTail) {
      return platformDefault;
    }
  }
  return value;
}
