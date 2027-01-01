import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xiaoji/data/note_repository.dart';
import 'package:xiaoji/data/note_store.dart';
import 'package:xiaoji/home/home_page.dart';
import 'package:xiaoji/models/note.dart';
import 'package:xiaoji/models/note_settings.dart';
import 'package:xiaoji/settings/about_page.dart';
import 'package:xiaoji/settings/backup_page.dart';
import 'package:xiaoji/settings/settings_page.dart';
import 'package:xiaoji/settings/tags_page.dart';
import 'package:xiaoji/settings/trash_page.dart';
import 'package:xiaoji/theme/app_theme.dart';

/// 入口收敛回归：把「入口按实现位置摆」改成「入口按用户任务摆」。
///
/// - 详情「更多」导出类收进二级菜单（见 note_actions_test.dart）；
/// - 语法速查与数据与隐私说明移到「关于」页；
/// - 设置页数据组三行、存储弹层三行大类；
/// - 首页卡片有可见的「⋯」（不再只靠长按发现）。
Future<void> _pumpFrames(WidgetTester tester, {int frames = 10}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<NoteRepository> _openRepository(
  WidgetTester tester, {
  ListDensity density = ListDensity.comfortable,
  bool withNotes = false,
}) async {
  final Directory tempDir =
      Directory.systemTemp.createTempSync('xiaoji_entry_');
  addTearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });
  late NoteRepository repository;
  await tester.runAsync(() async {
    final NoteStore store =
        await NoteStore.openAt(Directory(p.join(tempDir.path, 'Xiaoji')));
    repository = NoteRepository(store);
    await repository.load();
    if (withNotes) {
      for (var i = 1; i <= 2; i++) {
        await repository.upsert(
          Note(
            id: 'n$i',
            created: DateTime(2026, 11, i, 9),
            updated: DateTime(2026, 11, i, 10),
            body: '第 $i 条小记',
          ),
        );
      }
    }
    await repository.updateSettings(
      repository.settings.copyWith(density: density, backupTipShown: true),
    );
  });
  return repository;
}

void main() {
  testWidgets('设置页数据组三行：纯说明的「数据与隐私」不再占一级入口', (
    WidgetTester tester,
  ) async {
    final NoteRepository repository = await _openRepository(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: SettingsPage(repository: repository),
      ),
    );
    await _pumpFrames(tester);

    expect(find.text('备份与恢复'), findsOneWidget);
    expect(find.text('回收站'), findsOneWidget);
    expect(find.text('存储空间'), findsOneWidget);
    expect(find.text('数据与隐私'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('存储空间弹层：三行大类、清理为次要按钮、无重复「关闭」', (
    WidgetTester tester,
  ) async {
    final NoteRepository repository = await _openRepository(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: SettingsPage(repository: repository),
      ),
    );
    await _pumpFrames(tester);

    await tester.tap(find.text('存储空间'));
    // measureStorage() 走真实文件 IO：fakeAsync 里要让事件循环跑完再 pump。
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (find.text('笔记与附件').evaluate().isNotEmpty) {
        break;
      }
    }
    await _pumpFrames(tester);

    expect(find.text('存储空间'), findsWidgets);
    expect(find.text('笔记与附件'), findsOneWidget);
    expect(find.text('回收站与历史版本'), findsOneWidget);
    expect(find.text('备份'), findsOneWidget);
    // 派生数据不再单列，也不再拆成六行小数字。
    expect(find.text('搜索索引'), findsNothing);
    expect(find.text('笔记正文'), findsNothing);
    expect(find.text('附件与图片'), findsNothing);
    // 关闭靠下拉 / 点空白，弹层里不再重复一个按钮。
    expect(find.text('关闭'), findsNothing);
    expect(find.text('清理未使用附件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('关于页只保留应用身份与元信息，不再重复备份说明和语法帮助', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(theme: AppTheme.light(), home: const AboutPage()),
    );
    await _pumpFrames(tester);

    expect(find.text('开源许可'), findsOneWidget);
    expect(find.text('联系作者'), findsOneWidget);
    expect(find.text('项目主页'), findsOneWidget);
    expect(find.text('使用帮助'), findsNothing);
    expect(find.text('Markdown 语法速查'), findsNothing);
    expect(find.text('数据与隐私'), findsNothing);
    expect(find.text('存放位置'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置各页放大字体后标题不裁切，返回箭头中线不跳动', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final repository = await _openRepository(tester);
    final positions = <String, List<double>>{};
    for (final (title, page) in [
      ('设置', SettingsPage(repository: repository)),
      ('备份与恢复', BackupPage(repository: repository)),
      ('回收站', TrashPage(repository: repository)),
      ('标签管理', TagsPage(repository: repository)),
      ('关于', const AboutPage()),
    ]) {
      await tester.pumpWidget(MaterialApp(theme: AppTheme.light(), home: page));
      await _pumpFrames(tester);
      final text = tester.getRect(find.text(title));
      final back = tester.getCenter(find.byTooltip('返回'));
      positions[title] = [text.left, text.height, text.center.dy, back.dy];
    }
    for (final entry in positions.entries) {
      expect(entry.value, [positions['设置']!.first, closeTo(34, 1), 24, 24],
          reason: '标题左缘、行高、标题中线、返回键中线：$positions');
    }
  });

  testWidgets('设置页备份入口进入独立页面', (WidgetTester tester) async {
    final NoteRepository repository = await _openRepository(tester);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: SettingsPage(repository: repository),
    ));
    await _pumpFrames(tester);
    await tester.tap(find.text('备份与恢复'));
    await tester.pumpAndSettle();
    expect(find.text('立即备份'), findsOneWidget);
    expect(find.text('从备份恢复'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final ListDensity density in ListDensity.values) {
    testWidgets('$density：卡片可见「⋯」，点击打开与长按同一张动作菜单', (
      WidgetTester tester,
    ) async {
      final NoteRepository repository = await _openRepository(
        tester,
        density: density,
        withNotes: true,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: HomePage(repository: repository),
        ),
      );
      await _pumpFrames(tester);

      // 两条笔记各一个可见入口；空态文案也改成教学可见入口。
      expect(find.byTooltip('更多操作'), findsNWidgets(2));

      await tester.tap(find.byTooltip('更多操作').first);
      await tester.pumpAndSettle();
      expect(find.text('置顶'), findsOneWidget);
      expect(find.text('编辑标签'), findsOneWidget);
      expect(find.text('分享为图片'), findsOneWidget);
      expect(find.text('删除'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
