import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'pressable.dart';
import 'tag_palette.dart';

/// 标签胶囊（`#标签`）。
///
/// 列表卡片、详情页底部标签栏共用这一个规格：4 圆角、0.5 描边、
/// 11 号中等字重。颜色由 [TagPalette] 按标签名稳定生成 —— 同一个标签
/// 在列表和详情里颜色一致，不同标签颜色不同。
///
/// 尺寸按主流笔记（语雀/滴答）的「行内标记」规格收窄：高 18、左右 5、
/// 底色只留很淡的一层色相 —— 之前 22 高 / 20 高 + 16% / 10% 色底在白卡上
/// 仍像按钮，比正文还抢眼（用户反馈「标签背景太大太突兀」）。
class TagChip extends StatelessWidget {
  const TagChip({super.key, required this.label, this.isOverflow = false});

  final String label;

  /// 「+N」收纳 chip：中性灰，与真标签（彩色）区分开。
  final bool isOverflow;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final TagTone tone = TagPalette.toneFor(label, colors);
    return Container(
      // 用最小高度而不是固定 18：系统字体放大到 1.5 以上时，固定高会把
      // 文字裁掉；这里让 chip 跟着字号长高，正常字号下观感不变。
      constraints: const BoxConstraints(minHeight: 18),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: ShapeDecoration(
        color: isOverflow ? colors.accentBg : tone.background,
        shape: AppShape.outlined(
          AppRadius.chip,
          isOverflow
              ? colors.chipBorder.withValues(alpha: 0.6)
              : tone.border,
        ),
      ),
      // 不能用 Container 的 alignment：它会让容器撑满父级约束，
      // 在 Wrap 里就会变成一条通栏色块。widthFactor: 1 只取文字宽度。
      child: Center(
        widthFactor: 1,
        child: Text(
          isOverflow ? label : '#$label',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: AppFontSize.tag,
            height: 1,
            letterSpacing: 0,
            fontWeight: AppWeight.medium,
            color: isOverflow ? colors.secondary : tone.foreground,
          ),
        ),
      ),
    );
  }
}

/// 标签候选胶囊：标签弹层与首页「按标签筛选」弹层共用。
///
/// 已选用标签本色（带 ×，点一下取消），未选用中性色（带一个该标签的
/// 颜色圆点，点一下选中）。32 高连续圆角 + 0.5 细描边，与弹层按钮、
/// 输入框共用一套曲线；按压走 [AppPressable] 的整块蒙层，不引入
/// Material 水波纹。
class TagCandidateChip extends StatelessWidget {
  const TagCandidateChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  /// 标签名（不含 `#`，显示时自动补上）。
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final AppColors colors = AppColors.of(context);
    final TagTone tone = TagPalette.toneFor(label, colors);
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    // 选中态用标签本色加深一档的淡底 + 更清楚的同色描边：TagTone.background
    // 是给行内小胶囊用的 7% 淡底，放到 32 高的大胶囊上几乎看不出选中。
    final Color selectedFill = Color.alphaBlend(
      tone.foreground.withValues(alpha: dark ? 0.22 : 0.14),
      colors.page,
    );
    final Color selectedBorder =
        tone.foreground.withValues(alpha: dark ? 0.50 : 0.36);
    return AppPressable(
      onTap: onTap,
      pressedColor: AppPress.overlay(context),
      pressedScale: 0.98,
      pressedOpacity: 1,
      child: Container(
        height: 32,
        decoration: ShapeDecoration(
          color: selected ? selectedFill : colors.surface2,
          shape: AppShape.outlined(
            AppRadius.block,
            selected ? selectedBorder : colors.hairline,
          ),
        ),
        child: Padding(
          padding: EdgeInsets.only(
            left: 10,
            right: selected ? 8 : 10,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              // 未选态留一个色点：标签颜色仍然一眼可辨，但整体是中性色。
              if (!selected) ...<Widget>[
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: tone.foreground,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Text(
                '#$label',
                style: TextStyle(
                  fontSize: AppFontSize.label,
                  height: 1,
                  letterSpacing: 0.1,
                  color: selected ? tone.foreground : colors.secondary,
                  fontWeight:
                      selected ? AppWeight.medium : AppWeight.regular,
                ),
              ),
              if (selected) ...<Widget>[
                const SizedBox(width: 5),
                Icon(
                  Icons.close_rounded,
                  size: AppIcon.badge,
                  color: tone.foreground.withValues(alpha: 0.8),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
