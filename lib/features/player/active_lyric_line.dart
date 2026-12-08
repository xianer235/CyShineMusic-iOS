import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'player_controller.dart';

/// 当前正在唱的那一句歌词，没有就返回 null。
///
/// 单独抽成 provider 是为了**只在这一句变了的时候**才通知界面重建：
/// 播放位置每 200ms 变一次，如果让播放条直接 watch 整个播放状态，
/// 一句歌词要重建十几次。select 返回字符串，值相等时 Riverpod 直接跳过。
final activeLyricLineProvider = Provider<String?>((ref) {
  return ref.watch(
    playerControllerProvider.select((state) {
      if (state.track == null || state.lyrics.isEmpty) return null;
      final index = state.lyrics.activeIndex(state.position);
      if (index < 0 || index >= state.lyrics.lines.length) return null;
      final text = state.lyrics.lines[index].text.trim();
      return text.isEmpty ? null : text;
    }),
  );
});
