import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/editor/markdown_syntax_sheet.dart';
import 'package:xiaoji/theme/app_theme.dart';

/// Markdown 语法速查弹层：入口在「设置 › 关于 › Markdown 语法速查」。
/// （以前挂在详情页「更多」菜单里，属于全局帮助而非笔记操作，已移出。）
///
/// 这里只验证「能打开、关键写法都在、窄屏不溢出」——文案本身随时会调，
/// 逐字断言会把排版改动变成测试噪音。
void main() {
  Future<void> open(WidgetTester tester, {Size size = const Size(390, 844)}) async {
    tester.view.physicalSize = size * tester.view.devicePixelRatio;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => Center(
              child: TextButton(
                onPressed: () => showMarkdownSyntaxSheet(context),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  testWidgets('列出块级与行内两类写法', (WidgetTester tester) async {
    await open(tester);

    expect(find.text('Markdown 语法'), findsOneWidget);
    expect(find.text('块级'), findsOneWidget);
    expect(find.text('行内'), findsOneWidget);
    // 工具条里放不下的几个扩展语法必须在速查里，否则用户发现不了。
    for (final String code in <String>[
      '# 标题',
      '> 引用',
      '- [ ] 待办',
      '==高亮==',
      '~~删除线~~',
      '| 表头 | 格 |',
    ]) {
      expect(find.text(code), findsOneWidget, reason: code);
    }
    expect(find.text('知道了'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏（320dp）也能滚动查看，不溢出', (WidgetTester tester) async {
    await open(tester, size: const Size(320, 640));

    expect(tester.takeException(), isNull);
    // 内容比屏幕高，底部说明需要滚动才可见：滚动区必须能工作。
    await tester.drag(find.text('块级'), const Offset(0, -260));
    await tester.pumpAndSettle();
    expect(find.text('知道了'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
