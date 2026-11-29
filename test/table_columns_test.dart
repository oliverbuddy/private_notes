import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/ui/table_columns.dart';

void main() {
  group('TableColumnSizer.resolve', () {
    const double cap = TableColumnSizer.phoneColumnCap;
    const double min = 84;

    test('各列之和不足可用宽度：按比例补满', () {
      // 50 低于下限，先抬到 84；再按 100:84 补满到 300。
      final TableColumnLayout layout = TableColumnSizer.resolve(
        naturalWidths: <double>[100, 50],
        availableWidth: 300,
        minWidth: min,
        columnCap: cap,
      );
      expect(layout.widths[0], closeTo(300 * 100 / 184, 0.01));
      expect(layout.widths[1], closeTo(300 * 84 / 184, 0.01));
      expect(layout.total, closeTo(300, 0.01));
      expect(layout.overflows(300), isFalse);
    });

    test('内容宽度夹在下限与封顶之间', () {
      // 可用宽度放不下：只夹取、不补满。
      final TableColumnLayout layout = TableColumnSizer.resolve(
        naturalWidths: <double>[10, 400],
        availableWidth: 200,
        minWidth: min,
        columnCap: cap,
      );
      // 短列抬到下限，长列压到封顶。
      expect(layout.widths, <double>[min, cap]);
    });

    test('超过可用宽度：保持列宽不压缩，由调用方横向滚动', () {
      final TableColumnLayout layout = TableColumnSizer.resolve(
        naturalWidths: <double>[400, 400, 400],
        availableWidth: 300,
        minWidth: min,
        columnCap: cap,
      );
      expect(layout.widths, <double>[cap, cap, cap]);
      expect(layout.total, closeTo(cap * 3, 0.01));
      expect(layout.overflows(300), isTrue);
    });

    test('长图模式：放不下时按内容比例压到可用宽度', () {
      final TableColumnLayout layout = TableColumnSizer.resolve(
        naturalWidths: <double>[400, 300, 200, 100],
        availableWidth: 300,
        minWidth: min,
        columnCap: cap,
        fitToWidth: true,
      );
      // 4:3:2:1 的内容比例保持不变，总宽正好等于可用宽度。
      expect(layout.widths, <double>[120, 90, 60, 30]);
      expect(layout.overflows(300), isFalse);
    });

    test('长图模式不影响本来就放得下的表：与普通模式结果相同', () {
      final TableColumnLayout normal = TableColumnSizer.resolve(
        naturalWidths: <double>[100, 50],
        availableWidth: 300,
        minWidth: min,
        columnCap: cap,
      );
      final TableColumnLayout fit = TableColumnSizer.resolve(
        naturalWidths: <double>[100, 50],
        availableWidth: 300,
        minWidth: min,
        columnCap: cap,
        fitToWidth: true,
      );
      expect(fit.widths, normal.widths);
    });

    test('没有宽度约束（无限大）：只夹取、不补满', () {
      final TableColumnLayout layout = TableColumnSizer.resolve(
        naturalWidths: <double>[100, 50],
        availableWidth: double.infinity,
        minWidth: min,
        columnCap: cap,
      );
      expect(layout.widths, <double>[100, min]);
    });

    test('空列表返回零宽', () {
      final TableColumnLayout layout = TableColumnSizer.resolve(
        naturalWidths: const <double>[],
        availableWidth: 300,
        minWidth: min,
        columnCap: cap,
      );
      expect(layout.widths, isEmpty);
      expect(layout.total, 0);
    });

    test('所有列都没有宽度且下限为 0：等分可用宽度，不出 NaN', () {
      final TableColumnLayout layout = TableColumnSizer.resolve(
        naturalWidths: <double>[0, 0, 0],
        availableWidth: 300,
        minWidth: 0,
        columnCap: cap,
      );
      expect(layout.widths, <double>[100, 100, 100]);
      expect(layout.total, 300);
      expect(layout.widths.any((double w) => w.isNaN), isFalse);
    });

    test('所有列都没有宽度且没有宽度约束：全部为 0，不出 NaN', () {
      final TableColumnLayout layout = TableColumnSizer.resolve(
        naturalWidths: <double>[0, 0],
        availableWidth: double.infinity,
        minWidth: 0,
        columnCap: cap,
      );
      expect(layout.widths, <double>[0, 0]);
      expect(layout.total, 0);
    });
  });

  group('断点与下限', () {
    test('可用宽度不足 600 用手机封顶 156，达到用 240', () {
      expect(TableColumnSizer.columnCapFor(359), 156);
      expect(TableColumnSizer.columnCapFor(600), 240);
    });

    test('列宽下限 = 4 个汉字 + 左右内边距', () {
      expect(
        TableColumnSizer.minColumnWidthFor(
          const TextStyle(fontSize: 16),
          const EdgeInsets.symmetric(horizontal: 10),
        ),
        84,
      );
    });

    test('列宽下限跟随系统字体缩放', () {
      // 16 × 1.5 = 24，4 个字 96，加内边距 20。
      expect(
        TableColumnSizer.minColumnWidthFor(
          const TextStyle(fontSize: 16),
          const EdgeInsets.symmetric(horizontal: 10),
          textScaler: const TextScaler.linear(1.5),
        ),
        116,
      );
    });
  });

  testWidgets('TableLayoutScope：标记变化时依赖它的组件会重建',
      (WidgetTester tester) async {
    int builds = 0;
    bool? seen;
    Widget scope(bool fit) => MaterialApp(
          home: TableLayoutScope(
            fitToWidth: fit,
            child: Builder(
              builder: (BuildContext context) {
                builds++;
                seen = TableLayoutScope.fitToWidthOf(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        );

    await tester.pumpWidget(scope(false));
    expect(seen, isFalse);

    await tester.pumpWidget(scope(true));
    expect(seen, isTrue);
    expect(builds, 2);
  });

  testWidgets('没有 TableLayoutScope 时默认不是长图模式',
      (WidgetTester tester) async {
    bool? seen;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) {
            seen = TableLayoutScope.fitToWidthOf(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(seen, isFalse);
  });
}
