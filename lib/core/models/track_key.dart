/// 远程曲目在播放队列里的稳定 id。
///
/// 规则集中在这里，因为有三处必须完全一致：
///   - 入队时生成（`QueueItem.fromMusic`）；
///   - 列表探测按它索引「能不能播」的结论；
///   - 播放器把它写进失败名单、判断下一首该不该跳过。
///
/// 任何一处自己拼字符串，都会变成「探测说有源、播放却当它失败」这类
/// 很难查的错配。
String remoteTrackKey(String sourceCode, String musicId) {
  return '$sourceCode:$musicId:remote';
}

/// 本地曲目在播放队列里的 id（下载记录 id 派生）。
String localTrackKey(String entryId) => '$entryId:local';
