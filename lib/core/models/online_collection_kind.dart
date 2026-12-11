/// 在线集合的三种形态。同一个详情页承载三者，只在取数与文案上区分。
enum OnlineCollectionKind { playlist, leaderboard, album }

extension OnlineCollectionKindLabel on OnlineCollectionKind {
  /// 「歌单」「榜单」「专辑」——拼进标题、提示语、空态文案里。
  String get noun => switch (this) {
    OnlineCollectionKind.playlist => '歌单',
    OnlineCollectionKind.leaderboard => '榜单',
    OnlineCollectionKind.album => '专辑',
  };
}
