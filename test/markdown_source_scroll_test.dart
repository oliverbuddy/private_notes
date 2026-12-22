import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/data/note_repository.dart';
import 'package:xiaoji/data/note_store.dart';
import 'package:xiaoji/editor/lab/new_editor_page.dart';
import 'package:xiaoji/models/note.dart';
import 'package:xiaoji/theme/app_theme.dart';

/// 详情页「查看 Markdown」弹层：长源码必须能往下滑。
///
/// 回归用户反馈：弹层里的源码拖动完全不滚，长文只能看到第一屏。
/// 根因是 SelectableText 和全局 BouncingScrollPhysics 抢手势（附件预览页
/// 踩过同一个坑），这里同时锁住「能滚」和「不再用 SelectableText」。
Future<void> _pumpFrames(WidgetTester tester, {int frames = 8}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  testWidgets('长源码在弹层里可以向下滚动', (WidgetTester tester) async {
    final Directory tempDir =
        Directory.systemTemp.createTempSync('xiaoji_source_scroll_');
    addTearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    // 150 行：远超弹层可视高度，必须靠滚动才能看到结尾。
    final String body = List<String>.generate(
      150,
      (int i) => '第 ${i + 1} 行内容',
    ).join('\n');

    late NoteRepository repository;
    await tester.runAsync(() async {
      final NoteStore store =
          await NoteStore.openAt(Directory('${tempDir.path}/Xiaoji'));
      repository = NoteRepository(store);
      await repository.load();
      await repository.upsert(
        Note(
          id: 'source',
          created: DateTime(2026, 12, 9, 9),
          updated: DateTime(2026, 12, 9, 9),
          body: body,
        ),
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: NewEditorPage(
          repository: repository,
          note: repository.notes.first,
        ),
      ),
    );
    await _pumpFrames(tester, frames: 12);

    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    // 导出类动作在「分享与导出」二级菜单里。
    await tester.tap(find.text('分享与导出'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看 Markdown'));
    await tester.pumpAndSettle();

    // 源码区不能再用 SelectableText：它会和全局 BouncingScrollPhysics
    // 抢手势，真机上拖动不滚。
    expect(find.byType(SelectableText), findsNothing);
    expect(find.byType(Scrollbar), findsOneWidget);

    final Finder viewport = find.byType(SingleChildScrollView).last;
    final Rect viewRect = tester.getRect(viewport);
    final ScrollableState scrollable = tester.stateList<ScrollableState>(
      find.byType(Scrollable),
    ).last;
    expect(
      scrollable.position.maxScrollExtent,
      greaterThan(500),
      reason: '150 行源码必须超出可视高度，否则这条用例没有意义',
    );

    // 手指按在源码文字上向上滑（与用户真实操作一致）。
    final double beforeTop = tester.getRect(find.byType(SelectionArea)).top;
    await tester.dragFrom(
      Offset(viewRect.center.dx, viewRect.center.dy),
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();

    expect(
      scrollable.position.pixels,
      greaterThan(100),
      reason: '拖动后滚动位置没有变化，说明源码区还是滑不动',
    );
    expect(
      tester.getRect(find.byType(SelectionArea)).top,
      lessThan(beforeTop - 100),
      reason: '文本没有随滚动上移',
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });
}
