import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'player_controller.dart';

/// Dock 播放条上那一行歌词。
///
/// 只带「要显示的文本 + 这一句的时间信息」，**不带播放位置**：播放位置每
/// 200ms 变一次，provider 多带一个随位置变化的字段，整条播放条就会每秒
/// 重建五次。时间信息只在换句时才变，正好用来决定滚动节奏。
class DockLyricLine {
  const DockLyricLine({
    required this.text,
    required this.lineMs,
    required this.ended,
  });

  final String text;

  /// 这一句从开始到下一句开始的时长（毫秒）。
  ///
  /// 用它决定这一句要滚多快：一句只有两秒却四十个字，还按平时那点速度
  /// 慢慢挪，唱完了字还没走完；反过来一句八秒的短句就照常慢慢滚。
  final int lineMs;

  /// 这一句已经唱完（尾奏、间奏），界面把它压暗，表示「这句过去了」。
  final bool ended;

  @override
  bool operator ==(Object other) =>
      other is DockLyricLine &&
      other.text == text &&
      other.lineMs == lineMs &&
      other.ended == ended;

  @override
  int get hashCode => Object.hash(text, lineMs, ended);
}

/// 当前该显示的那一句歌词；前奏、没有歌词、这一句是制作人员时返回 null。
///
/// 单独抽成 provider 是为了**只在这一句变了的时候**才通知界面重建：
/// select 返回的值相等时 Riverpod 直接跳过，播放条的歌词行就不会跟着
/// 进度条一起抖。
final dockLyricLineProvider = Provider<DockLyricLine?>((ref) {
  return ref.watch(
    playerControllerProvider.select((state) {
      if (state.track == null || state.lyrics.isEmpty) return null;
      final at = state.lyrics.lineAt(state.position);
      if (at == null) return null;
      final line = state.lyrics.lines[at.index];
      final text = line.text.trim();
      if (text.isEmpty) return null;
      // 开头几行常是「作词 : 某某」「作曲 : 某某」，挂在播放条上既占地方
      // 又没有信息量；一句正文都没唱的时候，宁可留着歌名和歌手。
      if (isLyricCredit(text, index: at.index)) return null;
      return DockLyricLine(
        text: text,
        lineMs: (line.endMs - line.startMs).clamp(0, 1 << 30),
        ended: at.ended,
      );
    }),
  );
});

/// 兼容旧调用：只要文字。
final activeLyricLineProvider = Provider<String?>((ref) {
  return ref.watch(dockLyricLineProvider.select((line) => line?.text));
});

const _creditPattern = r'^(作词|作曲|作词作曲|编曲|制作人|监制|混音|录音|母带|'
    r'和声|吉他|贝斯|鼓|键盘|弦乐|出品|发行|统筹|企划|演唱|词|曲|'
    r'OP|SP|Lyrics|Lyricist|Composer|Composed\s+by|Arranger|'
    r'Arranged\s+by|Producer|Mixing|Mastering)\s*[:：]';

final _creditExp = RegExp(_creditPattern, caseSensitive: false);

final _instrumentalExp = RegExp(
  r'(纯音乐|没有填词的).*(欣赏|请听|纯音乐)',
  caseSensitive: false,
);

/// 这一行是不是「制作人员」而不是歌词。
///
/// 只在前 12 行里判断：真正歌词里偶尔也会出现「曲：」这种字样（比如
/// 念白），越往后越不像元数据，误杀一行歌词比漏掉一行元数据更糟。
bool isLyricCredit(String text, {required int index}) {
  if (index > 11) return false;
  final line = text.trim();
  if (line.isEmpty) return false;
  if (_instrumentalExp.hasMatch(line)) return true;
  return _creditExp.hasMatch(line);
}
