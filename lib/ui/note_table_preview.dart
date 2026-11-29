import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'table_columns.dart';

/// 列表卡片里的表格预览。
///
/// 正文第一块是表格时，列表里按**详情页的观感**画一张最多 5 行的小表：
/// 表头淡底加粗、数据行正文色、列宽与详情页同一套算法（[TableColumnSizer]，
/// 按内容分配、不是等分）。详情页放不下时靠横向滚动看后面的列，列表卡片
/// 里不滚动：超出卡片宽度直接裁切，右缘渐隐提示后面还有列。
class NoteTablePreview extends StatelessWidget {
  const NoteTablePreview({
    super.key,
    required this.rows,
    this.maxWidth = 460,
  });

  /// 第一行是表头，其余是数据行；每行列数可以不同（缺的补空）。
  final List<List<String>> rows;

  final double maxWidth;

  /// 单元格左右内边距：与详情页表格一致（见 `_tableCellDecorator` 同组的
  /// `cellPadding`），两处列宽才会算出同一个结果。
  static const double _cellHorizontalPadding = 10;

  /// 右缘渐隐的宽度：只提示「后面还有」，不遮住可读内容。
  static const double _fadeWidth = 24;

  /// 单元格最多显示几行。
  ///
  /// 预览不限制行数时，一个几千字符的单元格会按列宽折成上千行，把整张
  /// 卡片撑到数万像素高（实测 380 宽时单张表 29466px）——列表看起来
  /// 「滚不到底，中途停住」，后面的笔记永远滑不出来（用户反馈）。
  /// 预览只负责让用户认出这张表，截断比撑高安全。
  static const int _cellMaxLines = 2;

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) {
      return const SizedBox.shrink();
    }
    final AppColors colors = AppColors.of(context);
    final int columns = rows.fold<int>(
      1,
      (int max, List<String> row) => row.length > max ? row.length : max,
    );
    final TextStyle textStyle = TextStyle(
      fontSize: AppFontSize.body,
      height: 1.35,
      // 字距与详情页正文一致：列宽按它测算，两处才会算出同一个结果。
      letterSpacing: 0.3,
      color: colors.text,
    );
    // 与详情页表格同一套外框：描边画在裁剪层外面 + 内容内缩 1px 再圆角
    // 裁剪。Container 的 clipBehavior 会把 ClipPath 包在 DecoratedBox
    // 内部，描边和裁剪边界重合，单元格背景会把描边整条压掉（实测
    // 看起来「没有边框、没有圆角」）。
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadius.block),
          border: Border.all(color: colors.dividerStrong, width: 1),
        ),
        child: Padding(
          padding: const EdgeInsets.all(1),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.block - 1),
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                final double available = constraints.hasBoundedWidth
                    ? constraints.maxWidth
                    : maxWidth;
                final TableColumnLayout layout = _measure(
                  columns,
                  textStyle,
                  available,
                  textScaler: MediaQuery.textScalerOf(context),
                  direction: Directionality.of(context),
                );
                final Widget table = SizedBox(
                  width: layout.total,
                  child: _buildTable(columns, textStyle, layout, colors),
                );
                if (!layout.overflows(available)) {
                  return table;
                }
                // 裁到卡片宽度：左边对齐，右边超出的部分不显示。
                //
                // 这里的溢出是靠横向 ScrollView「只量宽、不滚动」实现的：
                // 之前用的是 OverflowBox，列表卡片的父级高度约束是无限的
                // （ListView 不知道子项多高），OverflowBox 在 performResize
                // 时把高度算成 Infinity 直接抛异常 —— release 下整张卡片
                // 变成空白且高度无穷大，用户看到的就是列表滚到一半停住、
                // 后面的笔记全都不显示（真机 464 宽时必现，测试默认
                // 800 宽表格不溢出所以一直没测到）。
                return SizedBox(
                  width: available,
                  child: ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (Rect bounds) => LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      // 渐隐区最右端留一点不透明度：最右边一列仍隐约可见，
                      // 用户才知道是「还有列」而不是表格到此为止。
                      colors: const <Color>[
                        Color(0xFFFFFFFF),
                        Color(0xFFFFFFFF),
                        Color(0x26FFFFFF),
                      ],
                      stops: <double>[
                        0,
                        ((available - _fadeWidth) / available).clamp(0, 1),
                        1,
                      ],
                    ).createShader(bounds),
                    child: ClipRect(
                      // 只裁切、不滚动（预览的可读性优先）：表格按列宽铺开后
                      // 超出卡片的部分由 ClipRect 裁掉。注意不能再用
                      // OverflowBox/ScrollView 去撑宽 —— 列表卡片的父级
                      // 高度约束是无限的，OverflowBox 会把高度算成 Infinity
                      // 抛异常（release 下整张卡片空白且无穷高，列表滚到它
                      // 就停住；真机 464 宽必现）。
                      child: table,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTable(
    int columns,
    TextStyle textStyle,
    TableColumnLayout layout,
    AppColors colors,
  ) {
    return Table(
      border: TableBorder(
        horizontalInside: BorderSide(color: colors.divider, width: 0.8),
        verticalInside: BorderSide(color: colors.divider, width: 0.8),
      ),
      columnWidths: <int, TableColumnWidth>{
        for (var i = 0; i < columns; i++)
          i: FixedColumnWidth(layout.widths[i]),
      },
      children: <TableRow>[
        for (var row = 0; row < rows.length; row++)
          TableRow(
            decoration: BoxDecoration(
              // 与编辑器表头同一套：浅色下 surface2 与 pageAlt 同色，
              // 深色下 surface2 比页面亮一档，不会变成纯黑条。
              color: row == 0 ? colors.surface2 : null,
            ),
            children: <Widget>[
              for (var column = 0; column < columns; column++)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: _cellHorizontalPadding,
                    vertical: 5,
                  ),
                  child: Text(
                    column < rows[row].length ? rows[row][column] : '',
                    style: textStyle.copyWith(
                      fontWeight: row == 0
                          ? AppWeight.semibold
                          : AppWeight.regular,
                    ),
                    maxLines: _cellMaxLines,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
      ],
    );
  }

  /// 列宽：每列取最长一行的单行文字宽度，再交给共用的 [TableColumnSizer]。
  ///
  /// 测量时带上这一行实际的字重（表头 semibold）与系统字体缩放，和格子里的
  /// `Text` 用同一套排版参数，算出的宽度才与详情页一致、放大字体时也不挤。
  TableColumnLayout _measure(
    int columns,
    TextStyle style,
    double available, {
    required TextScaler textScaler,
    required TextDirection direction,
  }) {
    const EdgeInsetsGeometry padding = EdgeInsets.symmetric(
      horizontal: _cellHorizontalPadding,
    );
    final List<double> natural = List<double>.filled(columns, 0);
    for (var r = 0; r < rows.length; r++) {
      final List<String> row = rows[r];
      final TextStyle rowStyle = style.copyWith(
        fontWeight: r == 0 ? AppWeight.semibold : AppWeight.regular,
      );
      for (var c = 0; c < row.length && c < columns; c++) {
        final TextPainter painter = TextPainter(
          text: TextSpan(text: row[c], style: rowStyle),
          textDirection: direction,
          textScaler: textScaler,
          maxLines: 1,
        )..layout();
        natural[c] = math.max(
          natural[c],
          painter.maxIntrinsicWidth + _cellHorizontalPadding * 2,
        );
        painter.dispose();
      }
    }
    return TableColumnSizer.resolve(
      naturalWidths: natural,
      availableWidth: available,
      minWidth: TableColumnSizer.minColumnWidthFor(
        style,
        padding,
        textScaler: textScaler,
      ),
      columnCap: TableColumnSizer.columnCapFor(available),
    );
  }
}
