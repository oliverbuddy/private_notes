import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;

import '../theme/app_theme.dart';
import 'table_columns.dart';

/// 列表卡片里的表格预览。
///
/// 正文第一块是表格时，列表里按**详情页的观感**画一张最多 5 行的小表：
/// 字号、行高、字距、单元格内边距、表头底色与边框都取详情页表格的同一套
/// 规格（见 `new_editor_page.dart` 的 tableBlock 规则），列宽也用同一套算法
/// （[TableColumnSizer]，按内容分配、不是等分）。详情页放不下时靠横向滚动
/// 看后面的列，列表卡片里不滚动：超出卡片宽度直接裁切，不做额外的渐隐。
class NoteTablePreview extends StatelessWidget {
  const NoteTablePreview({
    super.key,
    required this.rows,
    this.maxWidth = 460,
  });

  /// 第一行是表头，其余是数据行；每行列数可以不同（缺的补空）。
  final List<List<String>> rows;

  final double maxWidth;

  /// 单元格内边距：与详情页表格的 `cellPadding` 完全一致，
  /// 两处列宽与行高才会算出同一个结果。
  static const double _cellHorizontalPadding = 10;
  static const double _cellVerticalPadding = 7;

  /// 单元格最多显示几行。
  ///
  /// 预览不限制行数时，一个几千字符的单元格会按列宽折成上千行，把整张
  /// 卡片撑到数万像素高（实测 380 宽时单张表 29466px）——列表看起来
  /// 「滚不到底，中途停住」，后面的笔记永远滑不出来（用户反馈）。
  /// 因此预览只负责让用户认出这张表：常规内容（≤2 行）与详情页完全一致，
  /// 超长单元格截断，保证列表不会被一张表卡死。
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
      // 行高 / 字距 / 行距分布与详情页表格的 Styles.textStyle 一致；
      // 列宽按它测算，两处才会算出同一个结果。
      height: 1.7,
      letterSpacing: 0.3,
      leadingDistribution: TextLeadingDistribution.even,
      color: colors.text,
    );
    // 描边画在裁剪层外面 + 内容内缩 1px 再裁剪，单元格背景
    // 才不会把描边整条压掉（实测看起来「没有边框、没有圆角」）。
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          // 1dp 外框用连续圆角，和详情页表格的细线网格属于同一套语言；
          // 描边画在裁剪层外面 + 内容内缩 1px 再裁剪，单元格背景
          // 才不会把描边整条压掉（实测看起来「没有边框、没有圆角」）。
          shape: AppShape.outlined(
            AppRadius.block,
            colors.dividerStrong,
            width: 1,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(1),
          child: ClipPath(
            clipper: ShapeBorderClipper(
              shape: AppShape.continuous(AppRadius.block - 1),
            ),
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
                // 仅放开横向约束，避免卡片把分隔线挤到左侧。列表高度无界，
                // 必须跟随子表的实际高度，不能用 OverflowBox 默认的最大高度。
                return ClipRect(
                  child: OverflowBox(
                    fit: OverflowBoxFit.deferToChild,
                    alignment: Alignment.topLeft,
                    maxWidth: layout.total,
                    child: table,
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
        // 与详情页表格同色：dividerStrong 实色细线，浅色更轻、深色不刺眼。
        horizontalInside: BorderSide(color: colors.dividerStrong, width: 0.8),
        verticalInside: BorderSide(color: colors.dividerStrong, width: 0.8),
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
                TableCell(
                  verticalAlignment: row == 0
                      ? TableCellVerticalAlignment.middle
                      : TableCellVerticalAlignment.top,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: _cellHorizontalPadding,
                      vertical: _cellVerticalPadding,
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
