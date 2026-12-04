import 'dart:io';

/// 当前是否只能走蜂窝网络。
///
/// 用接口名判断，不引第三方插件：
/// - iOS：Wi-Fi 是 `en0`，蜂窝是 `pdp_ip0`；Wi-Fi 关掉时 en0 没有地址，
///   `NetworkInterface.list` 就不会列出来，所以「有 pdp 没 en0」＝ 蜂窝。
/// - Android：`wlan*` / `rmnet*`。
///
/// 判断失败时按「不是蜂窝」处理：宁可多下一点，也不要让用户点了下载却
/// 什么都没发生还找不到原因。
Future<bool> isOnCellularOnly() async {
  try {
    final interfaces = await NetworkInterface.list(
      includeLoopback: false,
      type: InternetAddressType.IPv4,
    );
    var wifi = false;
    var cellular = false;
    for (final interface in interfaces) {
      final name = interface.name.toLowerCase();
      if (name == 'en0' || name.startsWith('wlan')) wifi = true;
      if (name.startsWith('pdp_ip') || name.startsWith('rmnet')) cellular = true;
    }
    return cellular && !wifi;
  } catch (_) {
    return false;
  }
}
