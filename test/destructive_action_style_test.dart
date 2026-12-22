import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/models/note.dart';
import 'package:xiaoji/theme/app_theme.dart';
import 'package:xiaoji/ui/action_sheet.dart';
import 'package:xiaoji/ui/note_actions.dart';

/// 删除项只用红色警示，不能和「选中项」共用淡底 + 描边卡的视觉语言。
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

  testWidgets('删除项只靠红色警示，不使用选中感描边卡', (WidgetTester tester) async {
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
    // 文字与图标都只用 danger 红，没有淡红底和红描边卡。
    final Text label = tester.widget<Text>(find.text('删除'));
    expect(label.style?.color, colors.danger);
    final Icon icon = tester.widget<Icon>(
      find.byIcon(Icons.delete_outline_rounded),
    );
    expect(icon.color, colors.danger);
    for (final ShapeDecoration decoration in outlined(tester)) {
      expect(decoration.color, isNot(colors.danger.withValues(alpha: 0.06)));
    }
    // 7 个图标徽底 + 1 个描边取消按钮：删除项不再多出一张描边卡。
    expect(outlined(tester).length, 8);
    // 与上一项仍是空隙而非分隔线（防误触）。
    expect(find.byType(Divider), findsNWidgets(5));

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(picked, 'delete');
    expect(tester.takeException(), isNull);
  });
}
