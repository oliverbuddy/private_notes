import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/editor/tag_editor_sheet.dart';
import 'package:xiaoji/settings/backup_sheets.dart';
import 'package:xiaoji/theme/app_theme.dart';
import 'package:xiaoji/ui/pressable.dart';

/// 第一批 UI 精细美化的视觉契约：曲线、描边 token 与各处落地。
///
/// 逻辑一行没改，这里锁的是「曲线语言统一 + 描边分层」不回退：
/// 正圆 / 普通圆角 / Material 水波纹重新混进来都会被抓到。
void main() {
  group('曲线与描边 token', () {
    test('连续圆角与带描边圆角都走 squircle', () {
      final ShapeBorder plain = AppShape.continuous(AppRadius.card);
      final ShapeBorder outlined = AppShape.outlined(
        AppRadius.block,
        AppColors.light.hairline,
      );
      expect(plain, isA<RoundedSuperellipseBorder>());
      expect(outlined, isA<RoundedSuperellipseBorder>());
      expect((plain as RoundedSuperellipseBorder).side, BorderSide.none);
      expect((outlined as RoundedSuperellipseBorder).side.width, 0.5);
      expect(outlined.side.color, AppColors.light.hairline);
    });

    test('新圆角刻度固定，避免各页面再写死数字', () {
      expect(AppRadius.fab, 20);
      expect(AppRadius.grabber, 2.5);
      expect(AppRadius.snackAction, 6);
      expect(AppRadius.pin, 12);
      expect(AppRadius.badge, 20);
      expect(AppRadius.overlay, 4);
    });

    test('hairline 是极淡描边，深浅各自取值且不丢失于 copyWith/lerp', () {
      const AppColors light = AppColors.light;
      const AppColors dark = AppColors.dark;
      expect((light.hairline.a * 255).round(), lessThanOrEqualTo(0x20));
      expect((dark.hairline.a * 255).round(), lessThanOrEqualTo(0x20));
      expect(light.hairline, isNot(dark.hairline));

      final AppColors tinted =
          light.copyWith(hairline: const Color(0xFF112233));
      expect(tinted.hairline, const Color(0xFF112233));
      expect(light.hairline, AppColors.light.hairline);

      final AppColors halfway = light.lerp(dark, 0.5);
      expect(halfway.hairline, isNot(light.hairline));
      expect(halfway.hairline, isNot(dark.hairline));
    });
  });

  testWidgets('标签弹窗：两栏分组标题、连续圆角描边胶囊、无 Material 水波纹', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showTagEditorSheet(
                  context: context,
                  initialText: '旅行',
                  candidates: const <String>['旅行', '想法', '工作'],
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    // 两栏对称的小标题 + 未选数量。
    expect(find.text('已选标签'), findsOneWidget);
    expect(find.text('全部标签'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('已选 1'), findsOneWidget);

    // 胶囊与添加按钮都是「连续圆角 + 0.5 描边」，不再是 4dp 直角小方块。
    final Iterable<ShapeDecoration> outlined =
        find.byWidgetPredicate(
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
        ).evaluate().map<ShapeDecoration>(
          (Element element) => (element.widget as DecoratedBox).decoration
              as ShapeDecoration,
        );
    expect(outlined.length, greaterThanOrEqualTo(4));

    // 全站统一按压反馈：胶囊不再用 InkWell，走 AppPressable 蒙层。
    expect(find.byType(AppPressable), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('导出选项：整行卡片 + 选中态描边', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () =>
                    showBackupExportOptionsSheet(context, lockedCount: 0),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    final Iterable<ShapeDecoration> rows = find
        .byWidgetPredicate(
          (Widget widget) =>
              widget is DecoratedBox &&
              widget.decoration is ShapeDecoration &&
              (widget.decoration as ShapeDecoration).shape
                  is RoundedSuperellipseBorder,
        )
        .evaluate()
        .map<ShapeDecoration>(
          (Element element) =>
              (element.widget as DecoratedBox).decoration as ShapeDecoration,
        );
    // 两个选项行 + 「继续」按钮。
    expect(rows.length, greaterThanOrEqualTo(3));
    expect(
      rows.where((ShapeDecoration d) =>
          (d.shape as RoundedSuperellipseBorder).side.width > 0),
      hasLength(2),
    );
    // 选中项用主色浅底，未选页底。
    expect(
      rows.where((ShapeDecoration d) => d.color == AppColors.light.accentBg),
      hasLength(1),
    );
    expect(tester.takeException(), isNull);
  });
}
