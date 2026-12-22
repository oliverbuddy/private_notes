import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/models/note.dart';
import 'package:xiaoji/theme/app_theme.dart';
import 'package:xiaoji/ui/action_sheet.dart';
import 'package:xiaoji/ui/note_actions.dart';

/// 删除项只用红色文字 / 图标与红色图标徽底警示，整行不再套圆角红底；
/// 上方保留分隔线，和普通动作明确分开。
void main() {
  Note note() => Note(
        id: 'n1',
        created: DateTime(2026, 11, 1),
        updated: DateTime(2026, 11, 2),
        body: '正文',
      );

  Iterable<ShapeDecoration> outlined(WidgetTester tester) => find
      .byWidgetPredicate(
        (Widget widget) =>
            widget is DecoratedBox &&
            widget.decoration is ShapeDecoration &&
            (widget.decoration as ShapeDecoration).shape
                is RoundedSuperellipseBorder &&
            ((widget.decoration as ShapeDecoration).shape
                    as RoundedSuperellipseBorder)
                .side
                .width >
                0,
      )
      .evaluate()
      .map<ShapeDecoration>(
        (Element element) =>
            (element.widget as DecoratedBox).decoration as ShapeDecoration,
      );

  testWidgets('删除项只用红色警示与徽底，整行不套圆角红底', (
    WidgetTester tester,
  ) async {
    String? picked;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  picked = await showXiaojiActionSheet<String>(
                    context: context,
                    title: '120 字 · 8 行',
                    actions: buildNoteActions(note(), detail: true),
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    final AppColors colors = AppColors.of(
      tester.element(find.text('删除')),
    );
    // 文字与图标都只用 danger 红。
    final Text label = tester.widget<Text>(find.text('删除'));
    expect(label.style?.color, colors.danger);
    final Icon icon = tester.widget<Icon>(
      find.byIcon(Icons.delete_outline_rounded),
    );
    expect(icon.color, colors.danger);

    // 只有图标徽底是红淡底，整行不再有圆角红底卡片。
    final List<ShapeDecoration> shapes = outlined(tester).toList();
    expect(
      shapes.where(
        (ShapeDecoration d) =>
            d.color == colors.danger.withValues(alpha: 0.06),
      ),
      isEmpty,
    );
    expect(
      shapes.where(
        (ShapeDecoration d) =>
            d.color == colors.danger.withValues(alpha: 0.10),
      ),
      hasLength(1),
    );
    // 7 个图标徽底 + 1 个描边取消按钮。
    expect(shapes.length, 8);

    // 7 个动作之间有 6 条分隔线，删除项上方同样保留分隔线。
    expect(find.byType(Divider), findsNWidgets(6));

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(picked, 'delete');
    expect(tester.takeException(), isNull);
  });
}
