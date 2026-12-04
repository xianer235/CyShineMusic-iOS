import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/ui/empty_state.dart';
import '../../shell/shell_bottom_area.dart';

class EmptyPlaylistDetail extends StatelessWidget {
  const EmptyPlaylistDetail({super.key});

  @override
  Widget build(BuildContext context) {
    return AppEmptyState(
      icon: Icons.playlist_add_rounded,
      title: '歌单还是空的',
      message: '在歌曲页进入批量管理，即可把本地歌曲加入这里。',
      bottomInset: ShellBottomArea.contentPadding(context, 108),
    );
  }
}

class MissingPlaylist extends StatelessWidget {
  const MissingPlaylist({super.key});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: FilledButton.tonalIcon(
        onPressed: () => context.go('/playlists'),
        icon: const Icon(Icons.queue_music_rounded),
        label: const Text('前往歌单管理'),
      ),
    );
  }
}
