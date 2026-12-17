import 'package:flutter/material.dart';

/// 音乐库里可用的排序字段。
///
/// 本机页原本只有「标题 / 歌手 / 添加时间」三种；服务器库和离线页的
/// 曲目信息更适合再按专辑、时长、大小排（挑要删的文件时按大小最直观）。
/// 这里把字段集中成一套，弹层只有一份实现，各视图传自己支持的字段。
enum LibrarySortField {
  title('title', '标题', Icons.sort_by_alpha_rounded, true),
  artist('artist', '歌手', Icons.person_outline_rounded, true),
  album('album', '专辑', Icons.album_outlined, true),
  added('added', '添加时间', Icons.schedule_rounded, false),
  duration('duration', '时长', Icons.timer_outlined, false),
  size('size', '大小', Icons.storage_rounded, false);

  const LibrarySortField(
    this.code,
    this.label,
    this.icon,
    this.defaultAscending,
  );

  final String code;
  final String label;
  final IconData icon;

  /// 切到这个字段时的默认方向：时间/时长/大小默认从大到小，文字默认升序。
  final bool defaultAscending;

  static LibrarySortField fromCode(
    String? code, {
    LibrarySortField fallback = LibrarySortField.title,
  }) {
    for (final field in values) {
      if (field.code == code) return field;
    }
    return fallback;
  }
}

/// 排序弹层：上面选字段，下面选升序 / 降序。
Future<void> showLibrarySortSheet({
  required BuildContext context,
  required List<LibrarySortField> fields,
  required LibrarySortField initialField,
  required bool initialAscending,
  required void Function(LibrarySortField field, bool ascending) onChanged,
}) {
  final scheme = Theme.of(context).colorScheme;
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    barrierColor: scheme.scrim.withValues(alpha: 0.36),
    builder: (_) => _LibrarySortSheet(
      fields: fields,
      initialField: initialField,
      initialAscending: initialAscending,
      onChanged: onChanged,
    ),
  );
}

class _LibrarySortSheet extends StatefulWidget {
  const _LibrarySortSheet({
    required this.fields,
    required this.initialField,
    required this.initialAscending,
    required this.onChanged,
  });

  final List<LibrarySortField> fields;
  final LibrarySortField initialField;
  final bool initialAscending;
  final void Function(LibrarySortField field, bool ascending) onChanged;

  @override
  State<_LibrarySortSheet> createState() => _LibrarySortSheetState();
}

class _LibrarySortSheetState extends State<_LibrarySortSheet> {
  late LibrarySortField _field;
  late bool _ascending;

  @override
  void initState() {
    super.initState();
    _field = widget.initialField;
    _ascending = widget.initialAscending;
  }

  void _selectField(LibrarySortField field) {
    if (_field == field) return;
    setState(() {
      _field = field;
      _ascending = field.defaultAscending;
    });
    widget.onChanged(_field, _ascending);
  }

  void _selectDirection(Set<bool> selection) {
    if (selection.isEmpty) return;
    final ascending = selection.first;
    if (_ascending == ascending) return;
    setState(() => _ascending = ascending);
    widget.onChanged(_field, _ascending);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SafeArea(
      top: false,
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 2, 8, 10),
                  child: Text(
                    '歌曲排序',
                    style: theme.textTheme.titleLarge?.copyWith(
                      color: scheme.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                for (final field in widget.fields)
                  ListTile(
                    minTileHeight: 52,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    selected: field == _field,
                    selectedTileColor: scheme.secondaryContainer.withValues(
                      alpha: 0.72,
                    ),
                    leading: Icon(field.icon, size: 21),
                    title: Text(field.label),
                    trailing: field == _field
                        ? Icon(
                            Icons.check_rounded,
                            color: scheme.onSecondaryContainer,
                          )
                        : null,
                    onTap: () => _selectField(field),
                  ),
                const SizedBox(height: 16),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    '排列顺序',
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment<bool>(
                      value: true,
                      icon: Icon(Icons.arrow_upward_rounded),
                      label: Text('升序'),
                    ),
                    ButtonSegment<bool>(
                      value: false,
                      icon: Icon(Icons.arrow_downward_rounded),
                      label: Text('降序'),
                    ),
                  ],
                  selected: {_ascending},
                  onSelectionChanged: _selectDirection,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
