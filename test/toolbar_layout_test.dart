import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/editor/markdown_toolbar.dart';
import 'package:xiaoji/theme/app_theme.dart';
import 'package:xiaoji/ui/pressable.dart';

/// 详情页底部工具栏 / Aa 面板的跨机型布局回归。
///
/// 用户反馈「有的机型工具栏不好看」，实测两个问题：
///  - 320dp 窄屏上，三个内容按钮 + 撤销/还原 + 收键盘按 48dp 热区会
///    横向溢出 13dp；
///  - 320dp + 系统大字号时，结构组「分隔线 / 减少缩进」的标签被省略号截断。
/// 现在窄屏收一档热区（44dp）、标签按卡片宽度做 scaleDown，本文件把
/// 320 / 360 / 412dp 与 1.0 / 1.3 倍字号都覆盖，任何溢出或截断都会失败。
Future<void> _pump(
  WidgetTester tester,
  Widget child,
  double width,
  double scale,
) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Align(alignment: Alignment.bottomCenter, child: child),
      ),
    ),
  );
  await tester.pump();
}

Widget _toolbar() {
  return MarkdownToolbar(
    onCommand: (_) {},
    onAttachAction: (_) {},
    onHideKeyboard: () {},
    panel: MarkdownToolbarPanel.none,
    onPanelToggle: (_) {},
    onEditTags: () {},
    onUndo: () {},
    onRedo: () {},
    canUndo: true,
    canRedo: true,
  );
}

void main() {
  for (final double width in <double>[320, 360, 412]) {
    for (final double scale in <double>[1.0, 1.3]) {
      testWidgets(
        '工具栏 ${width.toInt()}dp x $scale 不溢出',
        (WidgetTester tester) async {
          await _pump(tester, _toolbar(), width, scale);
        },
      );
    }
  }

  for (final double width in <double>[320, 360]) {
    testWidgets('Aa 面板 ${width.toInt()}dp + 1.3 字号无溢出、标签完整',
        (WidgetTester tester) async {
      await _pump(
        tester,
        MarkdownTextStylePanel(
          active: const <MarkdownCommand>{},
          onPick: (_) {},
        ),
        width,
        1.3,
      );
      // 四组里最长的几个标签：窄屏 + 大字号时以前会被省略号截断。
      for (final String label in <String>[
        '待办',
        '无序',
        '有序',
        '引用',
        '加粗',
        '删除线',
        '行内码',
        '高亮',
        '链接',
        '分隔线',
        '代码块',
        '表格',
        '缩进',
        '减少缩进',
      ]) {
        final RenderParagraph paragraph =
            tester.renderObject<RenderParagraph>(find.text(label));
        expect(
          paragraph.didExceedMaxLines,
          isFalse,
          reason: '$label 在 ${width.toInt()}dp + 1.3 下被截断',
        );
      }
    });
  }

  testWidgets('Aa 面板窄屏大字下同排图标和标签分别对齐', (tester) async {
    await _pump(
      tester,
      MarkdownTextStylePanel(active: const {MarkdownCommand.bold}, onPick: (_) {}),
      320,
      1.3,
    );
    for (final row in [
      ['待办', '无序', '有序', '引用'],
      ['加粗', '删除线', '行内码', '高亮', '链接'],
      ['分隔线', '代码块', '表格', '缩进', '减少缩进'],
    ]) {
      final icons = <double>[];
      final labels = <double>[];
      for (final label in row) {
        final card = find.widgetWithText(AppPressable, label);
        final icon = find.descendant(of: card, matching: find.byType(Icon));
        icons.add(tester.getCenter(icon).dy);
        labels.add(tester.getCenter(find.text(label)).dy);
      }
      expect(icons, everyElement(closeTo(icons.first, 0.5)), reason: '$row 图标未对齐');
      expect(labels, everyElement(closeTo(labels.first, 0.5)), reason: '$row 标签未对齐');
    }
  });

  testWidgets('Aa 面板放大字体后分组名和标题按钮仍为单行', (tester) async {
    await _pump(
      tester,
      MarkdownTextStylePanel(active: const <MarkdownCommand>{}, onPick: (_) {}),
      320,
      1.5,
    );
    for (final label in ['标题', '段落', '文字', '结构', '正文', 'H1', 'H2', 'H3']) {
      final paragraph = tester.renderObject<RenderParagraph>(find.text(label));
      expect(paragraph.size.height, lessThan(30), reason: '$label 不应换行');
      expect(paragraph.didExceedMaxLines, isFalse);
    }
  });

  testWidgets('附件面板 320dp + 1.3 字号不溢出', (WidgetTester tester) async {
    await _pump(
      tester,
      MarkdownAttachPanel(onPick: (_) {}),
      320,
      1.3,
    );
  });

  testWidgets('附件面板三张卡片等宽铺满，圆角背景不贴着图标缩成一小块', (
    WidgetTester tester,
  ) async {
    await _pump(tester, MarkdownAttachPanel(onPick: (_) {}), 360, 1.0);

    final List<double> widths = <double>[];
    for (final String label in <String>['相册', '拍照', '文件']) {
      final Finder card = find.ancestor(
        of: find.text(label),
        matching: find.byType(AppPressable),
      );
      expect(card, findsOneWidget);
      final double cardWidth = tester.getSize(card).width;
      widths.add(cardWidth);

      // 背景圆角矩形必须和整张卡片同宽，而不是包着图标文字缩成一小块。
      final Finder background = find.descendant(
        of: card,
        matching: find.byType(DecoratedBox),
      );
      expect(
        tester.getSize(background).width,
        closeTo(cardWidth, 0.5),
        reason: '$label 卡片背景必须铺满整格',
      );
      expect(cardWidth, greaterThan(80));
    }
    expect((widths[0] - widths[1]).abs(), lessThan(0.5));
    expect((widths[1] - widths[2]).abs(), lessThan(0.5));
    expect(tester.takeException(), isNull);
  });
}
