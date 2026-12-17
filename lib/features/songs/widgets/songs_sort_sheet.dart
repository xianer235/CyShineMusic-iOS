import 'package:flutter/material.dart';

import '../songs_toolbar_state.dart';
import 'library_sort_sheet.dart';

/// 本机歌曲库（含歌单详情）沿用的排序入口。
///
/// 视觉与交互统一交给 [showLibrarySortSheet]：本机只提供「标题 / 歌手 /
/// 添加时间」三个字段，弹层本身只有一份实现。
Future<void> showSongsSortSheet({
  required BuildContext context,
  required SongSortMode initialMode,
  required bool initialAscending,
  required void Function(SongSortMode mode, bool ascending) onChanged,
}) {
  const fields = <LibrarySortField>[
    LibrarySortField.title,
    LibrarySortField.artist,
    LibrarySortField.added,
  ];
  LibrarySortField fieldFor(SongSortMode mode) => switch (mode) {
    SongSortMode.title => LibrarySortField.title,
    SongSortMode.artist => LibrarySortField.artist,
    SongSortMode.added => LibrarySortField.added,
  };
  SongSortMode modeFor(LibrarySortField field) => switch (field) {
    LibrarySortField.artist => SongSortMode.artist,
    LibrarySortField.added => SongSortMode.added,
    _ => SongSortMode.title,
  };
  return showLibrarySortSheet(
    context: context,
    fields: fields,
    initialField: fieldFor(initialMode),
    initialAscending: initialAscending,
    onChanged: (field, ascending) => onChanged(modeFor(field), ascending),
  );
}
