import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// 表格列宽算法：详情页、主页列表预览、分享长图共用同一份。
///
/// 规则（与语雀 / 飞书文档手机端一致）：
///  - 每列宽度取「单行内容宽度」，夹在 [minWidth, columnCap] 之间；
///  - 各列之和不足可用宽度时按比例补满，表格始终铺满正文宽；
///  - 超过可用宽度时不压缩列宽，由调用方横向滚动（列表里裁切）；
///  - 长图模式（[TableLayoutScope.fitToWidth]）下宽表按内容比例压到
///    可用宽度，保证整张表都出现在图里。
abstract final class TableColumnSizer {
  /// 手机上单列宽度上限。
  static const double phoneColumnCap = 156;

  /// 平板等宽屏上单列宽度上限。
  static const double wideColumnCap = 240;

  /// 可用宽度达到这个值就算宽屏。
  static const double wideBreakpoint = 600;

  static double columnCapFor(double availableWidth) =>
      availableWidth >= wideBreakpoint ? wideColumnCap : phoneColumnCap;

  /// 列宽下限：4 个汉字 + 单元格左右内边距，短列不至于被挤成一字一行。
  static double minColumnWidthFor(
    TextStyle style,
    EdgeInsetsGeometry padding, {
    TextScaler textScaler = TextScaler.noScaling,
  }) =>
      padding.horizontal + textScaler.scale(style.fontSize ?? 16) * 4;

  /// 由每列的单行内容宽度算出实际列宽。
  ///
  /// [availableWidth] 传无限大表示没有宽度约束：只夹取、不补满。
  static TableColumnLayout resolve({
    required List<double> naturalWidths,
    required double availableWidth,
    required double minWidth,
    required double columnCap,
    bool fitToWidth = false,
  }) {
    final int count = naturalWidths.length;
    if (count == 0) {
      return const TableColumnLayout(widths: <double>[], total: 0);
    }
    final List<double> capped = <double>[
      for (final double width in naturalWidths)
        width.clamp(minWidth, columnCap),
    ];
    final double cappedSum = capped.fold(0, (double sum, double w) => sum + w);
    if (cappedSum <= 0) {
      // 所有列都没有可用宽度（内容为空且下限为 0）：按可用宽度等分。
      // 不处理的话下面的补满会算出 0/0 = NaN，整张表都画不出来。
      if (!availableWidth.isFinite) {
        return TableColumnLayout(
          widths: List<double>.filled(count, 0),
          total: 0,
        );
      }
      final double each = availableWidth / count;
      return TableColumnLayout(
        widths: List<double>.filled(count, each),
        total: availableWidth,
      );
    }
    final List<double> widths;
    if (!availableWidth.isFinite || cappedSum >= availableWidth && !fitToWidth) {
      widths = capped;
    } else if (cappedSum < availableWidth) {
      final double scale = availableWidth / cappedSum;
      widths = <double>[for (final double width in capped) width * scale];
    } else {
      // 长图模式：放不下也要整张进图，按内容比例压到可用宽度。
      final List<double> bases = <double>[
        for (final double width in naturalWidths) math.max(width, minWidth),
      ];
      final double baseSum =
          bases.fold(0, (double sum, double w) => sum + w);
      widths = <double>[
        for (final double base in bases) availableWidth * base / baseSum,
      ];
    }
    return TableColumnLayout(
      widths: widths,
      total: widths.fold(0, (double sum, double w) => sum + w),
    );
  }
}

/// 一张表各列的最终宽度。
class TableColumnLayout {
  const TableColumnLayout({required this.widths, required this.total});

  final List<double> widths;

  /// 各列宽度之和，即表格的真实宽度。
  final double total;

  /// 是否超出可用宽度（需要横向滚动或裁切）。
  bool overflows(double availableWidth) => total > availableWidth + 0.5;
}

/// 长图模式标记：宽表在长图里换行显示完整，而不是只截到可视的那几列。
///
/// 包在文档布局外层，表格组件通过 [fitToWidthOf] 读取。
class TableLayoutScope extends InheritedWidget {
  const TableLayoutScope({
    super.key,
    required this.fitToWidth,
    required super.child,
  });

  final bool fitToWidth;

  static bool fitToWidthOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TableLayoutScope>()?.fitToWidth ??
      false;

  @override
  bool updateShouldNotify(TableLayoutScope oldWidget) =>
      oldWidget.fitToWidth != fitToWidth;
}
