import 'package:flutter/material.dart';

/// 二级页统一的返回箭头。
///
/// 图标、尺寸、提示语集中在这里，避免每个页面各画一套（原来只有 6 个页面
/// 有箭头，其余页面进去后只能点底部 tab 跳走）。
class ShellBackButton extends StatelessWidget {
  const ShellBackButton({
    super.key,
    required this.onPressed,
    this.onImage = false,
  });

  final VoidCallback onPressed;

  /// 压在封面/头图上时为 true，前景改用白色。
  final bool onImage;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: '返回上一页',
      onPressed: onPressed,
      icon: Icon(
        Icons.arrow_back_ios_new_rounded,
        color: onImage ? Colors.white : scheme.onSurface,
        size: 21,
      ),
    );
  }
}
