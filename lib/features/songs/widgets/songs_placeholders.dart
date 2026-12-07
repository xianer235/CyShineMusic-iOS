import 'package:flutter/material.dart';

import '../../../core/ui/empty_state.dart';
import '../../../core/ui/expressive_loading_status.dart';
import '../../shell/shell_bottom_area.dart';
import 'library_action_strip.dart';

/// 本机视图的搜索框（独立搜索路由里用）。
/// 实现在 [LibrarySearchField]，NAS 与离线就地展开的是同一个控件。
class SongsSearchBar extends StatelessWidget {
  const SongsSearchBar({
    super.key,
    required this.controller,
    this.focusNode,
    required this.query,
    this.autofocus = false,
    required this.onChanged,
    required this.onClear,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final String query;
  final bool autofocus;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return LibrarySearchField(
      key: const ValueKey('songs-search-bar'),
      controller: controller,
      focusNode: focusNode,
      hintText: '搜索歌曲、歌手或专辑',
      autofocus: autofocus,
      clearable: query.isNotEmpty,
      onChanged: onChanged,
      onClear: onClear,
    );
  }
}

class SongListDivider extends StatelessWidget {
  const SongListDivider({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Divider(
      height: 1,
      thickness: 0.7,
      indent: 66,
      endIndent: 4,
      color: scheme.outlineVariant.withValues(alpha: 0.3),
    );
  }
}

class SongsLoading extends StatelessWidget {
  const SongsLoading({super.key});

  @override
  Widget build(BuildContext context) {
    return ExpressiveLoadingStatus(
      title: '正在整理本地音乐',
      subtitle: '正在读取本地音乐文件夹与歌曲信息，请稍候',
      bottomPadding: ShellBottomArea.contentPadding(context, 108),
    );
  }
}

class EmptySongs extends StatelessWidget {
  const EmptySongs({super.key, this.error, this.playlistMode = false});

  final String? error;
  final bool playlistMode;

  @override
  Widget build(BuildContext context) {
    final normalizedError = error?.trim();
    final hasError = normalizedError != null && normalizedError.isNotEmpty;

    return AppEmptyState(
      icon: hasError
          ? Icons.sync_problem_rounded
          : playlistMode
          ? Icons.queue_music_rounded
          : Icons.library_music_outlined,
      isError: hasError,
      title: hasError
          ? '暂时无法读取歌曲'
          : playlistMode
          ? '歌单还是空的'
          : '还没有本地歌曲',
      message: hasError
          ? normalizedError
          : playlistMode
          ? '添加歌曲后，会按歌单中的顺序显示在这里。'
          : '本地音乐文件夹里的歌曲会自动出现在这里，也可以下拉重新扫描。',
      hint: playlistMode ? null : (hasError ? '下拉重试' : '下拉重新扫描'),
      bottomInset: ShellBottomArea.contentPadding(context, 108),
    );
  }
}

class EmptySongSearch extends StatelessWidget {
  const EmptySongSearch({super.key});

  @override
  Widget build(BuildContext context) {
    return AppEmptyState(
      icon: Icons.search_off_rounded,
      title: '没有匹配的歌曲',
      message: '换一个歌曲名、歌手或专辑试试',
      bottomInset: ShellBottomArea.contentPadding(context, 108),
    );
  }
}
