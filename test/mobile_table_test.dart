// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_editor/super_editor.dart';
import 'package:xiaoji/editor/lab/mobile_table.dart';
import 'package:xiaoji/editor/lab/xiaoji_markdown.dart';
import 'package:xiaoji/theme/app_theme.dart';
import 'package:xiaoji/ui/note_table_preview.dart';
import 'package:xiaoji/ui/table_columns.dart';

/// 带真实表格样式的视图模型：正文 16 号、字距 0.3、内边距 10、表头 surface2
/// 底色，与详情页样式表里的 tableBlock 规则保持一致。
///
/// 直接调 `createViewModel` 拿到的是内核默认样式（内边距 8、没有底色），
/// 列宽与表头相关的断言必须先套上真实样式。
MarkdownTableViewModel styledViewModel(String markdown) {
  final MutableDocument document = deserializeXiaojiMarkdown(markdown);
  final TableBlockNode table = document.whereType<TableBlockNode>().single;
  final MarkdownTableViewModel viewModel =
      const MobileTableComponentBuilder()
          .createViewModel(document, table)! as MarkdownTableViewModel;
  viewModel.applyStyles(
    <String, dynamic>{
      Styles.textStyle: const TextStyle(
        fontSize: AppFontSize.body,
        height: 1.7,
        letterSpacing: 0.3,
        leadingDistribution: TextLeadingDistribution.even,
      ),
      Styles.inlineTextStyler: defaultInlineTextStyler,
      TableStyles.cellPadding: const CascadingPadding.symmetric(
        horizontal: 10,
        vertical: 7,
      ),
      TableStyles.cellDecorator: ({
        required int rowIndex,
        required int columnIndex,
        required AttributedText cellText,
        required Map<String, dynamic> cellMetadata,
      }) =>
          rowIndex == 0
              ? BoxDecoration(color: AppColors.light.surface2)
              : null,
    },
  );
  return viewModel;
}

void main() {
  group('MobileTableComponentBuilder', () {
    test('表格节点交给 MobileTable 渲染', () {
      final MutableDocument document = deserializeXiaojiMarkdown(
        '| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |',
      );
      final TableBlockNode table = document.whereType<TableBlockNode>().single;

      const MobileTableComponentBuilder builder =
          MobileTableComponentBuilder();
      final SingleColumnLayoutComponentViewModel? viewModel =
          builder.createViewModel(document, table);

      expect(viewModel, isA<MarkdownTableViewModel>());
    });

    test('非表格节点不接管', () {
      final MutableDocument document = deserializeXiaojiMarkdown('普通段落');
      final TextNode paragraph = document.getNodeAt(0)! as TextNode;

      const MobileTableComponentBuilder builder =
          MobileTableComponentBuilder();
      expect(builder.createViewModel(document, paragraph), isNull);
    });
  });

  group('表格列宽（TableColumnSizer）', () {
    /// 在 [width] 宽的盒子里渲染一张表，可选切到长图模式、调整系统字体缩放。
    Future<Table> pumpTable(
      WidgetTester tester,
      String markdown, {
      double width = 360,
      bool fitToWidth = false,
      double textScale = 1,
    }) async {
      final MarkdownTableViewModel viewModel = styledViewModel(markdown);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          builder: (BuildContext context, Widget? child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: TableLayoutScope(
                  fitToWidth: fitToWidth,
                  child: MobileTable(
                    componentKey: GlobalKey(),
                    viewModel: viewModel,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      return tester.widget<Table>(find.byType(Table));
    }

    Finder horizontalScrollable() => find.descendant(
          of: find.byType(MobileTable),
          matching: find.byType(SingleChildScrollView),
        );

    List<double> widthsOf(Table table) =>
        <double>[for (var i = 0; i < table.children.first.children.length; i++)
          (table.columnWidths![i]! as FixedColumnWidth).value];

    testWidgets('表头与主页卡片同一对齐：均为左对齐，内网格同用 dividerStrong', (
      WidgetTester tester,
    ) async {
      const String markdown = '| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |';
      final Table table = await pumpTable(tester, markdown);
      // 内核解析器把表头硬编码成居中；详情页要覆盖回左对齐，
      // 与数据行、主页卡片预览落在同一条左缘。
      final RichText header = tester.widget<RichText>(
        find
            .descendant(
              of: find.byType(Table),
              matching: find.byType(RichText),
            )
            .first,
      );
      expect(header.textAlign, TextAlign.left);
      expect(
        table.border?.horizontalInside.color,
        AppColors.light.dividerStrong,
        reason: '内网格与主页预览同色（实色 dividerStrong）',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: NoteTablePreview(
              rows: <List<String>>[
                <String>['名称', '数量'],
                <String>['苹果', '3'],
              ],
            ),
          ),
        ),
      );
      final Text previewHeader = tester.widget<Text>(find.text('名称'));
      expect(
        previewHeader.textAlign ?? TextAlign.left,
        TextAlign.left,
        reason: '主页表格预览的表头保持左对齐，与详情页一致',
      );
    });

    testWidgets('窄表按内容定宽并补满正文宽，不出横向滚动', (WidgetTester tester) async {
      const String markdown =
          '| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |';
      final Table table = await pumpTable(tester, markdown);
      // 外框内缩 1px：表格可用宽度 = 360 - 2。
      expect(tester.getSize(find.byType(Table)).width, 358);
      expect(horizontalScrollable(), findsNothing);
      final List<double> widths = widthsOf(table);
      expect(widths.length, 2);
      expect(widths.reduce((a, b) => a + b), closeTo(358, 0.01));
      // 两列内容都很短，都落在下限（4 个汉字 + 内边距）上，按比例补满后等宽。
      expect(widths[0], closeTo(widths[1], 0.01));
      // 内容多的列更宽：备注列文字长，名称列短。
      final Table weighted = await pumpTable(
        tester,
        '| 名称 | 备注 |\n| --- | --- |\n| 苹果 | 这是一个很长的备注文字 |\n'
            '| 香蕉 | 又一个很长的备注文字 |',
      );
      final List<double> weightedWidths = widthsOf(weighted);
      expect(weightedWidths[1], greaterThan(weightedWidths[0]));
    });

    testWidgets('宽表超出正文宽时横向滚动，列宽不被压缩', (WidgetTester tester) async {
      const String markdown =
          '| 第一列标题文字很长 | 第二列标题文字很长 | 第三列标题文字很长 | 第四列标题文字很长 |\n'
          '| --- | --- | --- | --- |\n'
          '| 内容内容内容内容 | 内容内容内容内容 | 内容内容内容内容 | 内容内容内容内容 |';
      final Table table = await pumpTable(tester, markdown);
      final List<double> widths = widthsOf(table);
      // 每列都超过封顶 156，保持 156 不压缩。
      for (final double width in widths) {
        expect(width, closeTo(156, 0.01));
      }
      expect(tester.getSize(find.byType(Table)).width, closeTo(156 * 4, 0.01));
      expect(horizontalScrollable(), findsOneWidget);
      final SingleChildScrollView scroll =
          tester.widget<SingleChildScrollView>(horizontalScrollable());
      expect(scroll.scrollDirection, Axis.horizontal);
    });

    testWidgets('长图模式：宽表换行压到正文宽，不出横向滚动', (WidgetTester tester) async {
      const String markdown =
          '| 第一列标题文字很长 | 第二列标题文字很长 | 第三列标题文字很长 | 第四列标题文字很长 |\n'
          '| --- | --- | --- | --- |\n'
          '| 内容内容内容内容 | 内容内容内容内容 | 内容内容内容内容 | 内容内容内容内容 |';
      final Table table =
          await pumpTable(tester, markdown, fitToWidth: true);
      expect(horizontalScrollable(), findsNothing);
      expect(tester.getSize(find.byType(Table)).width, closeTo(358, 0.01));
      // 四列内容一样长，压下来仍然等宽。
      for (final double width in widthsOf(table)) {
        expect(width, closeTo(358 / 4, 0.01));
      }
    });

    testWidgets('长短表头共享垂直中线，数据行仍从顶部读起', (tester) async {
      const long = '这是一个需要换行的较长标题';
      const markdown = '| $long | 数量 |\n| --- | --- |\n| $long | 3 |';
      final offsets = <double>[];
      for (final table in [
        MobileTable(componentKey: GlobalKey(), viewModel: styledViewModel(markdown)),
        const NoteTablePreview(rows: [[long, '数量'], [long, '3']]),
      ]) {
        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(body: SizedBox(width: 300, child: table)),
        ));
        final texts = find.descendant(
          of: find.byType(Table), matching: find.byType(RichText),
        );
        final cells = List.generate(4, (i) => tester.getRect(texts.at(i)));
        expect(cells[0].height, greaterThan(cells[1].height));
        offsets.add(cells[0].center.dy - cells[1].center.dy);
        expect(cells[2].top, closeTo(cells[3].top, 0.5));
        expect(cells[1].left, closeTo(cells[3].left, 0.5));
      }
      expect(offsets, everyElement(closeTo(0, 0.5)), reason: '详情、首页的表头中线偏差');
    });

    testWidgets('表头底色画在整行上：部分标题换行时其他标题格不露白',
        (WidgetTester tester) async {
      const String markdown =
          '| 一个很长很长很长很长很长的标题 | 短 |\n| --- | --- |\n| 甲 | 乙 |';
      final Table table = await pumpTable(tester, markdown);
      final TableRow header = table.children.first;
      expect(
        (header.decoration! as BoxDecoration).color,
        AppColors.light.surface2,
      );
      // 表头各格自己不再上色：格子的底色只到文字高度，行高被别的格子
      // 撑高后下面就会露白。
      for (final Widget cell in header.children) {
        final box = (cell as TableCell).child as DecoratedBox;
        expect(box.decoration, const BoxDecoration());
      }
      // 数据行没有底色。
      expect(
        (table.children[1].decoration as BoxDecoration?)?.color,
        isNull,
      );
    });

    testWidgets('系统字体放大时列宽按放大后的文字测量，不把内容挤成多余的换行',
        (WidgetTester tester) async {
      const String markdown =
          '| 甲甲甲甲甲 | 乙乙乙乙乙 | 丙丙丙丙丙 |\n| --- | --- | --- |\n| 1 | 2 | 3 |';
      // 默认字号：三列之和不足正文宽，补满后每列约 119。
      final Table normal = await pumpTable(tester, markdown);
      expect(widthsOf(normal).reduce((double a, double b) => a + b),
          closeTo(358, 0.01));

      // 同一个组件实例上把字体放大到 1.5 倍：每个字 24 宽，5 个字加内边距
      // 至少 140。列宽缓存必须跟着字体缩放失效、重新测量。
      final Table scaled = await pumpTable(tester, markdown, textScale: 1.5);
      for (final double width in widthsOf(scaled)) {
        expect(width, greaterThanOrEqualTo(140));
      }
      // 三列加起来超过正文宽：按主流做法横向滚动，而不是压缩列宽。
      expect(horizontalScrollable(), findsOneWidget);

      // 调回默认字号：恢复到补满正文宽的布局。
      final Table restored = await pumpTable(tester, markdown);
      expect(widthsOf(restored).reduce((double a, double b) => a + b),
          closeTo(358, 0.01));
      expect(horizontalScrollable(), findsNothing);
    });
  });

  group('主页预览与详情页列宽一致', () {
    /// 同一份内容、同一个可用宽度，两处的列宽必须相同。
    Future<void> expectSameWidths(
      WidgetTester tester,
      String markdown,
      List<List<String>> rows, {
      double textScale = 1,
    }) async {
      final MarkdownTableViewModel viewModel = styledViewModel(markdown);

      Future<Table> pump(Widget child) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            builder: (BuildContext context, Widget? child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(textScale),
              ),
              child: child!,
            ),
            home: Scaffold(
              body: Center(child: SizedBox(width: 360, child: child)),
            ),
          ),
        );
        return tester.widget<Table>(find.byType(Table));
      }

      final Table detail = await pump(
        MobileTable(componentKey: GlobalKey(), viewModel: viewModel),
      );
      final double detailWidth = tester.getSize(find.byType(Table)).width;
      final Table preview =
          await pump(NoteTablePreview(rows: rows, maxWidth: 360));
      expect(
        tester.getSize(find.byType(Table)).width,
        closeTo(detailWidth, 0.5),
        reason: '宽表只裁切，不挤压实际列宽导致首页和详情的分隔线错位',
      );

      final int columns = detail.children.first.children.length;
      for (var i = 0; i < columns; i++) {
        final double detailWidth =
            (detail.columnWidths![i]! as FixedColumnWidth).value;
        final double previewWidth =
            (preview.columnWidths![i]! as FixedColumnWidth).value;
        expect(previewWidth, closeTo(detailWidth, 0.01), reason: '第 $i 列');
      }
    }

    testWidgets('窄表：两处列宽相同', (WidgetTester tester) async {
      await expectSameWidths(
        tester,
        '| 名称 | 备注 |\n| --- | --- |\n| 苹果 | 这是一个很长的备注文字 |\n'
            '| 香蕉 | 又一个很长的备注文字 |',
        <List<String>>[
          <String>['名称', '备注'],
          <String>['苹果', '这是一个很长的备注文字'],
          <String>['香蕉', '又一个很长的备注文字'],
        ],
      );
    });

    testWidgets('宽表：两处列宽相同，预览裁切不出滚动', (WidgetTester tester) async {
      await expectSameWidths(
        tester,
        '| 第一列标题文字很长 | 第二列标题文字很长 | 第三列标题文字很长 | 第四列标题文字很长 |\n'
            '| --- | --- | --- | --- |\n'
            '| 内容内容内容内容 | 内容内容内容内容 | 内容内容内容内容 | 内容内容内容内容 |',
        <List<String>>[
          <String>['第一列标题文字很长', '第二列标题文字很长', '第三列标题文字很长', '第四列标题文字很长'],
          <String>['内容内容内容内容', '内容内容内容内容', '内容内容内容内容', '内容内容内容内容'],
        ],
      );
      // 预览在卡片里不滚动：整块宽度不超过卡片，超出部分直接裁切。
      expect(
        find.descendant(
          of: find.byType(NoteTablePreview),
          matching: find.byType(SingleChildScrollView),
        ),
        findsNothing,
      );
      expect(
        tester.getSize(find.byType(NoteTablePreview)).width,
        lessThanOrEqualTo(360),
      );
      // 与详情页一致：不做右缘渐隐，只用 ClipRect 裁掉超出的列。
      expect(
        find.descendant(
          of: find.byType(NoteTablePreview),
          matching: find.byType(ShaderMask),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(NoteTablePreview),
          matching: find.byType(ClipRect),
        ),
        findsOneWidget,
      );
    });

    testWidgets('预览表格的字号/行高/内边距与详情页规格一致', (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: NoteTablePreview(
                  rows: <List<String>>[
                    <String>['名称', '备注'],
                    <String>['苹果', '很短的备注'],
                  ],
                  maxWidth: 360,
                ),
              ),
            ),
          ),
        ),
      );

      // 详情页 tableBlock 的 Styles.textStyle：16 号 / 行高 1.7 / 字距 0.3。
      final Iterable<Text> texts = tester.widgetList<Text>(
        find.descendant(
          of: find.byType(NoteTablePreview),
          matching: find.byType(Text),
        ),
      );
      expect(texts, isNotEmpty);
      for (final Text text in texts) {
        expect(text.style!.fontSize, AppFontSize.body);
        expect(text.style!.height, 1.7);
        expect(text.style!.letterSpacing, 0.3);
      }

      // 详情页 tableBlock 的 cellPadding：水平 10 / 垂直 7。
      expect(
        find.descendant(
          of: find.byType(NoteTablePreview),
          matching: find.byWidgetPredicate(
            (Widget widget) =>
                widget is Padding &&
                widget.padding ==
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          ),
        ),
        findsNWidgets(4),
      );
    });

    testWidgets('系统字体放大 1.5 倍：两处列宽仍然相同', (WidgetTester tester) async {
      await expectSameWidths(
        tester,
        '| 甲甲甲甲甲 | 乙乙乙乙乙 | 丙丙丙丙丙 |\n| --- | --- | --- |\n| 1 | 2 | 3 |',
        <List<String>>[
          <String>['甲甲甲甲甲', '乙乙乙乙乙', '丙丙丙丙丙'],
          <String>['1', '2', '3'],
        ],
        textScale: 1.5,
      );
    });
  });

  group('MobileTable 长按', () {
    testWidgets('按住表格时暂停编辑器的长按选块，抬起后恢复', (WidgetTester tester) async {
      disableLongPressSelectionForSuperlist = false;
      addTearDown(() => disableLongPressSelectionForSuperlist = false);

      final MutableDocument document = deserializeXiaojiMarkdown(
        '| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |',
      );
      final TableBlockNode table = document.whereType<TableBlockNode>().single;
      final MarkdownTableViewModel viewModel =
          const MobileTableComponentBuilder()
              .createViewModel(document, table)! as MarkdownTableViewModel;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: MobileTable(
              componentKey: GlobalKey(),
              viewModel: viewModel,
            ),
          ),
        ),
      );

      final Offset center =
          tester.getCenter(find.textContaining('苹果', findRichText: true));
      final TestGesture gesture = await tester.startGesture(center);
      await tester.pump();
      expect(
        disableLongPressSelectionForSuperlist,
        isTrue,
        reason: '按住表格时必须先关掉内核的长按选块，避免和文本选择抢',
      );

      await gesture.up();
      await tester.pump();
      expect(
        disableLongPressSelectionForSuperlist,
        isFalse,
        reason: '抬起后要恢复，正文长按选词不受影响',
      );
    });

    testWidgets('表格只画内网格，四边交给圆角容器', (WidgetTester tester) async {
      final MutableDocument document = deserializeXiaojiMarkdown(
        '| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |',
      );
      final TableBlockNode table = document.whereType<TableBlockNode>().single;
      final MarkdownTableViewModel viewModel =
          const MobileTableComponentBuilder()
              .createViewModel(document, table)! as MarkdownTableViewModel;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: MobileTable(
              componentKey: GlobalKey(),
              viewModel: viewModel,
            ),
          ),
        ),
      );

      // 四边交给圆角容器画，Table 自身只留内部分隔线，
      // 否则外边框会被圆角裁成不到半像素、看起来「没有边框」。
      final Table tableWidget = tester.widget<Table>(find.byType(Table));
      final TableBorder border = tableWidget.border!;
      expect(border.top, BorderSide.none);
      expect(border.bottom, BorderSide.none);
      expect(border.left, BorderSide.none);
      expect(border.right, BorderSide.none);
      expect(border.horizontalInside, isNot(BorderSide.none));

      // 外圈容器带圆角，且描边画在裁剪层外面（Container 的 clipBehavior
      // 会把 ClipPath 包在 DecoratedBox 里，描边会被单元格背景压掉）。
      final DecoratedBox frame = tester.widget<DecoratedBox>(
        find
            .ancestor(
              of: find.byType(Table),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final BoxDecoration decoration = frame.decoration as BoxDecoration;
      expect(decoration.borderRadius, BorderRadius.circular(AppRadius.block));
      expect(decoration.border!.top.width, 1);
      expect(decoration.border!.top.color, AppColors.light.dividerStrong);

      // 内容再内缩 1px 做圆角裁剪，不覆盖描边。
      final ClipRRect clip = tester.widget<ClipRRect>(
        find
            .ancestor(of: find.byType(Table), matching: find.byType(ClipRRect))
            .first,
      );
      expect(
        clip.borderRadius,
        BorderRadius.circular(AppRadius.block - 1),
      );
    });
  });
}
