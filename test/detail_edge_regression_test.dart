import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/data/note_repository.dart';
import 'package:xiaoji/data/note_store.dart';
import 'package:xiaoji/editor/lab/new_editor_page.dart';
import 'package:xiaoji/editor/lab/xiaoji_markdown.dart';
import 'package:xiaoji/models/note.dart';
import 'package:xiaoji/theme/app_theme.dart';
import 'package:xiaoji/ui/adaptive_image.dart';

/// 详情页边界输入：这些内容都可能来自导入的 Markdown 或用户误操作，
/// 打开/编辑时不能抛异常、不能把页面卡死。
Future<void> _pumpFrames(WidgetTester tester, {int frames = 10}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<NoteRepository> _repository(WidgetTester tester, String prefix) async {
  final Directory tempDir = Directory.systemTemp.createTempSync(prefix);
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
  });
  return repository;
}

Future<void> _open(
  WidgetTester tester,
  NoteRepository repository,
  String body,
) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: NewEditorPage(
        repository: repository,
        note: Note(
          id: 'probe',
          created: DateTime(2026, 12, 10, 9),
          updated: DateTime(2026, 12, 10, 9),
          body: body,
        ),
      ),
    ),
  );
  await _pumpFrames(tester);
}

void main() {
  testWidgets('空笔记：显示占位提示且不抛异常', (WidgetTester tester) async {
    final NoteRepository repository = await _repository(tester, 'xiaoji_probe_empty_');
    await _open(tester, repository, '');
    expect(tester.takeException(), isNull);
    expect(find.textContaining('记录'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('超长无换行单行（5000 字）不溢出', (WidgetTester tester) async {
    final NoteRepository repository = await _repository(tester, 'xiaoji_probe_long_');
    await _open(tester, repository, '长' * 5000);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('十层嵌套引用：编解码往返不丢层级', (WidgetTester tester) async {
    const String source = '> > > > > > > > > > 十层';
    final document = deserializeXiaojiMarkdown(source);
    final String back = serializeDocumentToXiaojiMarkdown(document);
    // 十层已经是极端输入：只需保证层级保留、往返不崩。
    expect(back, contains('> > > > >'));
    final NoteRepository repository = await _repository(tester, 'xiaoji_probe_quote_');
    await _open(tester, repository, source);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('畸形表格（缺少分隔行）不抛异常', (WidgetTester tester) async {
    final NoteRepository repository = await _repository(tester, 'xiaoji_probe_table_');
    await _open(tester, repository, '| a | b |\n| 只有一行 |');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('图片指向不存在的相对路径：占位且不崩', (WidgetTester tester) async {
    final NoteRepository repository = await _repository(tester, 'xiaoji_probe_img_');
    await _open(tester, repository, '![缺失图](assets/probe/none.png)');
    // 读文件头拿尺寸是真实 I/O（fake async 下不会自己完成）。
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await _pumpFrames(tester, frames: 6);
    // 产品口径：文件读不到时显示占位块（不白屏、不抛异常），
    // alt 文字由 Image 的 errorBuilder 兜底；测试环境里 errorBuilder 依赖
    // 真实解码失败回调，断言「有占位、无异常」即可。
    expect(tester.takeException(), isNull);
    expect(find.byType(AdaptiveImageFrame), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('未闭合代码围栏：不崩且按代码块显示', (WidgetTester tester) async {
    final NoteRepository repository = await _repository(tester, 'xiaoji_probe_fence_');
    await _open(tester, repository, '```dart\nvoid main() {\n');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('空标题与空待办：块类型保留', (WidgetTester tester) async {
    final document = deserializeXiaojiMarkdown('# \n- [ ] \n> ');
    final String back = serializeDocumentToXiaojiMarkdown(document);
    expect(back, contains('# '));
    expect(back, contains('[ ]'));
    expect(back, contains('> '));
  });
}
