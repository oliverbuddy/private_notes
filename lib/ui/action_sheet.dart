import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'pressable.dart';
import 'show_sheet.dart';

/// 底部动作菜单里的一项。
class SheetAction<T> {
  const SheetAction({
    required this.value,
    required this.label,
    this.icon,
    this.destructive = false,
    this.selected = false,
  });

  /// 选中后通过 [showXiaojiActionSheet] 返回给调用方。
  final T value;

  final String label;
  final IconData? icon;

  /// 危险操作（红色文字），用于删除。
  final bool destructive;

  /// 当前生效项：文字用主色并显示对勾（用于「小图/大图」这类单选）。
  final bool selected;
}

/// 统一的动作菜单（主页长按、详情「⋯」等）。
///
/// 移动端沿用底部动作菜单（HarmonyOS 规格，见下方实现）。
Future<T?> showXiaojiActionSheet<T>({
  required BuildContext context,
  required String title,
  required List<SheetAction<T>> actions,
}) {
  return showXiaojiSheet<T>(
    context: context,
    builder: (BuildContext sheetContext) {
      final AppColors colors = AppColors.of(sheetContext);
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (title.isNotEmpty)
                Padding(
                  // 与确认弹层同一左缘（16），不再额外缩进 4dp。
                  padding: const EdgeInsets.fromLTRB(0, 8, 0, 12),
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.sheetTitle.copyWith(color: colors.text),
                  ),
                ),
              // 动作多到超过屏幕（详情页 9 项 + 小屏 / 大字号）时列表要能滚，
              // 否则 Column 直接溢出：最后几项和「取消」被裁掉，用户点不到。
              // Flexible 在内容不多时仍然按内容高度收缩，不改变常规观感。
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      for (var i = 0; i < actions.length; i++) ...<Widget>[
                        if (i > 0)
                          // 危险项单独成组：与上一项留一段空隙而不是画分隔线，
                          // 拇指滑到最后一项时不容易误触删除。
                          actions[i].destructive
                              ? const SizedBox(height: AppSpace.sm)
                              : Divider(
                                  height: 0.5,
                                  thickness: 0.5,
                                  indent: AppSpace.lg,
                                  color: colors.divider,
                                ),
                        _ActionRow<T>(action: actions[i]),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              AppPressable(
                onTap: () => Navigator.of(sheetContext).pop(),
                pressedScale: 1,
                child: Container(
                  height: AppSize.button,
                  alignment: Alignment.center,
                  decoration: ShapeDecoration(
                    color: colors.surface2,
                    shape: AppShape.outlined(
                      AppRadius.button,
                      colors.hairline,
                    ),
                  ),
                  child: Text(
                    '取消',
                    style: TextStyle(
                      fontSize: AppFontSize.body,
                      height: 1,
                      fontWeight: AppWeight.medium,
                      color: colors.accent,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _ActionRow<T> extends StatelessWidget {
  const _ActionRow({required this.action});

  final SheetAction<T> action;

  @override
  Widget build(BuildContext context) {
    final AppColors colors = AppColors.of(context);
    final Color foreground = action.destructive
        ? colors.danger
        : (action.selected ? colors.accent : colors.text);
    // 图标统一坐在 30dp 连续圆角徽底上：普通项中性淡底、选中项主色淡底、
    // 危险项红淡底。菜单里 7 项并排时，图标不再是一排散落的细线。
    final Color badgeColor = action.destructive
        ? colors.danger.withValues(alpha: 0.10)
        : (action.selected ? colors.accentBg : colors.surface2);
    final Color badgeBorder = action.destructive
        ? colors.danger.withValues(alpha: 0.35)
        : (action.selected
            ? colors.accent.withValues(alpha: 0.35)
            : colors.hairline);
    final Widget row = SizedBox(
      height: AppSize.actionRow,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
        child: Row(
          children: <Widget>[
            if (action.icon != null) ...<Widget>[
              Container(
                width: 30,
                height: 30,
                decoration: ShapeDecoration(
                  color: badgeColor,
                  shape: AppShape.outlined(AppRadius.block, badgeBorder),
                ),
                child: Icon(
                  action.icon,
                  size: AppIcon.compact,
                  color: foreground,
                ),
              ),
              const SizedBox(width: AppSpace.md),
            ],
            Expanded(
              child: Text(
                action.label,
                style: TextStyle(
                  fontSize: AppFontSize.body,
                  height: 1,
                  fontWeight: action.selected
                      ? AppWeight.semibold
                      : AppWeight.regular,
                  color: foreground,
                ),
              ),
            ),
            if (action.selected)
              Icon(Icons.check_rounded,
                  size: AppIcon.chevron, color: colors.accent),
          ],
        ),
      ),
    );
    return AppPressable(
      onTap: () => Navigator.of(context).pop(action.value),
      pressedScale: 1,
      child: action.destructive
          // 删除整行收成一张淡红描边卡，和上面的普通动作明确分区。
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm),
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: colors.danger.withValues(alpha: 0.06),
                  shape: AppShape.outlined(AppRadius.pin, badgeBorder),
                ),
                child: row,
              ),
            )
          : row,
    );
  }
}
