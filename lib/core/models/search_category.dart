/// 搜索分类。
///
/// 单曲：手机本地 SDK 和网关都能搜，实测最快，所以永远是默认分类；
/// 专辑 / 歌单：只有网关能搜（上游是重页面，比单曲慢一截），
/// 因此切过去才发请求，不在打开搜索时一起并发。
enum SearchCategory {
  song('song'),
  album('album'),
  playlist('playlist');

  const SearchCategory(this.code);

  /// 网关 `/api/search?type=` 的取值。
  final String code;

  bool get isCollection => this != SearchCategory.song;

  static SearchCategory fromCode(String? code) {
    return switch (code) {
      'album' => SearchCategory.album,
      'playlist' => SearchCategory.playlist,
      _ => SearchCategory.song,
    };
  }
}
