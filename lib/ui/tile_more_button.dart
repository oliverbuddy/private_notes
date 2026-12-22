import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'app_icon_button.dart';

/// 列表卡片上的「⋯」：把笔记动作菜单从「只有长按」变成可见入口。
///
/// 两种密度共用。40vp 热区（项目最小可点规格）、图标 22、三级文字色 ——
/// 与详情页顶栏「更多」、标签管理页行尾的「⋯」同一套图标与语义。
/// 长按卡片仍然保留（老用户的肌肉记忆），这里只是把入口显性化。
class TileMoreButton extends StatelessWidget {
  const TileMoreButton({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final AppColors colors = AppColors.of(context);
    return AppIconButton(
      icon: Icons.more_horiz_rounded,
      onTap: onTap,
      iconSize: AppIcon.action,
      hitSize: 40,
      backgroundSize: 32,
      color: colors.tertiary,
      tooltip: '更多操作',
    );
  }
}
