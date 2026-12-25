import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/data/note_repository.dart';
import 'package:xiaoji/data/note_store.dart';
import 'package:xiaoji/editor/lab/selection_toolbar.dart';
import 'package:xiaoji/editor/markdown_toolbar.dart';
import 'package:xiaoji/editor/tag_editor_sheet.dart';
import 'package:xiaoji/home/home_page.dart';
import 'package:xiaoji/models/note.dart';
import 'package:xiaoji/security/pin_pad.dart';
import 'package:xiaoji/settings/backup_sheets.dart';
import 'package:xiaoji/settings/tags_page.dart';
import 'package:xiaoji/theme/app_theme.dart';
import 'package:xiaoji/ui/app_icon_button.dart';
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

    // 紧凑布局：标题行显示「标签 + 已选 N + 取消/完成」，
    // 不再有分组标题、分隔线与底部按钮行。
    expect(find.text('标签'), findsOneWidget);
    expect(find.text('已选 1'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
    expect(find.text('已选标签'), findsNothing);
    expect(find.text('全部标签'), findsNothing);
    expect(find.byType(Divider), findsNothing);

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
    expect(outlined.length, greaterThanOrEqualTo(3));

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

  Future<NoteRepository> makeRepository(
    WidgetTester tester,
    String prefix,
  ) async {
    final Directory tempDir =
        Directory.systemTemp.createTempSync(prefix);
    addTearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });
    late NoteRepository repository;
    await tester.runAsync(() async {
      final NoteStore store =
          await NoteStore.openAt(Directory('${tempDir.path}/Xiaoji'));
      repository = NoteRepository(store);
      await repository.load();
      await repository.upsert(
        Note(
          id: 'n1',
          created: DateTime(2026, 12, 1, 8),
          updated: DateTime(2026, 12, 1, 9),
          tags: const <String>['读书', '旅行'],
          body: '带标签的一条',
        ),
      );
      await repository.updateSettings(
        repository.settings.copyWith(backupTipShown: true),
      );
    });
    return repository;
  }

  testWidgets('标签筛选弹层与搜索栏统一精修组件，无原生水波纹', (
    WidgetTester tester,
  ) async {
    final NoteRepository repository =
        await makeRepository(tester, 'xiaoji_filter_');
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomePage(repository: repository),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }

    await tester.tap(find.byIcon(Icons.sell_outlined));
    await tester.pumpAndSettle();

    // 弹层标题回到与其它弹层一致的 sheetTitle，而不是旧的 12 号 caption。
    final Text title = tester.widget<Text>(find.text('按标签筛选'));
    expect(title.style?.fontSize, AppFontSize.subtitle);
    expect(title.style?.fontWeight, AppWeight.medium);
    // 「管理」走全站 AppPressable 蒙层，不再用 TextButton 水波纹。
    expect(find.widgetWithText(TextButton, '管理'), findsNothing);
    expect(find.widgetWithText(AppPressable, '管理'), findsOneWidget);
    // 候选胶囊与标签弹层共用 TagCandidateChip：32 高、连续圆角描边、
    // 整块 AppPressable；弹层里没有 InkWell。
    final Finder sheetTag = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.text('#读书'),
    );
    final Finder chip = find.ancestor(
      of: sheetTag,
      matching: find.byType(AppPressable),
    );
    expect(chip, findsOneWidget);
    expect(tester.getSize(chip).height, 32);
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(InkWell),
      ),
      findsNothing,
    );
    final Iterable<ShapeDecoration> chipDecorations = find
        .descendant(of: chip, matching: find.byType(DecoratedBox))
        .evaluate()
        .map((Element element) =>
            (element.widget as DecoratedBox).decoration)
        .whereType<ShapeDecoration>();
    expect(
      chipDecorations.any(
        (ShapeDecoration d) =>
            d.shape is RoundedSuperellipseBorder &&
            (d.shape as RoundedSuperellipseBorder).side.width > 0,
      ),
      isTrue,
    );

    // 点标签筛选并收起弹层。
    await tester.tap(sheetTag);
    await tester.pumpAndSettle();
    expect(repository.activeTag, '读书');

    // 清除筛选后进入搜索态：搜索框连续圆角描边，清除 / 取消走 AppPressable。
    repository.setActiveTag(null);
    await tester.pump();
    await tester.tap(find.byIcon(Icons.search_rounded).first);
    await tester.pump();
    await tester.enterText(find.byType(TextField), '一');
    await tester.pump();
    expect(find.widgetWithText(TextButton, '取消'), findsNothing);
    expect(find.widgetWithText(AppPressable, '取消'), findsOneWidget);
    final Finder clear = find.ancestor(
      of: find.byIcon(Icons.close_rounded),
      matching: find.byType(AppPressable),
    );
    expect(clear, findsOneWidget);
    await tester.tap(clear);
    await tester.pump();
    expect(repository.query, isEmpty);
    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is Container &&
            widget.decoration is ShapeDecoration &&
            (widget.decoration as ShapeDecoration).shape
                is RoundedSuperellipseBorder &&
            ((widget.decoration as ShapeDecoration).shape
                    as RoundedSuperellipseBorder)
                .side
                .width >
                0,
      ),
      findsWidgets,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('标签管理页行尾与合并弹层统一按压反馈', (
    WidgetTester tester,
  ) async {
    final NoteRepository repository =
        await makeRepository(tester, 'xiaoji_tags_page_');
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: TagsPage(repository: repository),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }

    // 行尾「…」是 AppIconButton（AppPressable），不是原生 IconButton。
    expect(find.byType(IconButton), findsNothing);
    expect(find.byType(AppIconButton), findsWidgets);

    await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('合并到其他标签'));
    await tester.pumpAndSettle();
    expect(find.text('合并到'), findsOneWidget);
    expect(find.byType(InkWell), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑器工具条、选区胶囊与锁屏键盘统一走 AppPressable', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              MarkdownToolbar(
                onCommand: (_) {},
                onAttachAction: (_) {},
                onHideKeyboard: () {},
                panel: MarkdownToolbarPanel.none,
                onPanelToggle: (_) {},
                onEditTags: () {},
              ),
              SelectionCapsule(
                actions: <SelectionCapsuleAction>[
                  SelectionCapsuleAction('复制', () {}),
                ],
              ),
              PinEntry(value: '', onChanged: (_) {}),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    // 不再混入 Material 水波纹：全站交互统一走 AppPressable。
    expect(find.byType(InkWell), findsNothing);
    expect(find.byType(InkResponse), findsNothing);
    expect(find.byType(AppPressable), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
