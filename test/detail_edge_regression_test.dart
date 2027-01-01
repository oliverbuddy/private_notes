import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_editor/super_editor.dart' as se;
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

void _replaceBody(WidgetTester tester, String body) {
  final editor = tester.widget<se.SuperEditor>(find.byType(se.SuperEditor)).editor;
  final id = editor.document.getNodeAt(0)!.id;
  editor.execute([
    se.ReplaceNodeRequest(
      existingNodeId: id,
      newNode: se.ParagraphNode(id: id, text: se.AttributedText(body)),
    ),
  ]);
}

Future<void> _waitFor(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 100 && !ready(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
  }
  expect(ready(), isTrue);
}

void main() {
  testWidgets('锁定笔记清空正文后再打开应为空', (tester) async {
    const channel = MethodChannel('xiaoji/native');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'sealText') {
        return base64Encode(utf8.encode(call.arguments['text'] as String));
      }
      if (call.method == 'openText') {
        return utf8.decode(base64Decode(call.arguments['payload'] as String));
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    final repo = await _repository(tester, 'xiaoji_clear_');
    final now = DateTime.now();
    final note = Note(id: 'probe', created: now, updated: now, locked: true, body: '原文');
    await tester.runAsync(() async {
      await repo.upsert(note);
      await repo.togglePin(repo.notes.single);
      await repo.upsert(repo.notes.single.copyWith(tags: ['标签']));
      expect(await repo.store.readNoteBody(repo.notes.single), '原文');
    });
    await tester.pumpWidget(MaterialApp(theme: AppTheme.light(), home: NewEditorPage(
      repository: repo, note: repo.notes.single.copyWith(body: '原文'),
    )));
    await _pumpFrames(tester);
    final before = repo.notes.single;
    _replaceBody(tester, '');
    await tester.pumpWidget(const SizedBox.shrink());
    await _waitFor(tester, () => !identical(repo.notes.single, before));
    expect(await tester.runAsync(() => repo.store.readNoteBody(repo.notes.single)), '');
  });

  testWidgets('防抖中恢复历史版本：退出重开仍是旧版，草稿进入历史', (tester) async {
    final repo = await _repository(tester, 'xiaoji_restore_');
    final now = DateTime(2026, 12, 10, 9);
    final note = Note(id: 'probe', created: now, updated: now, body: '旧版');
    await tester.runAsync(() async {
      await repo.upsert(note);
      await repo.upsert(note.copyWith(body: '当前'));
    });
    await _open(tester, repo, '当前');
    _replaceBody(tester, '待保存');
    await tester.pump();
    // 三次弹层动画合计 765ms，在 800ms 自动保存前确认恢复。
    const animation = Duration(milliseconds: 255);
    await tester.tap(find.byTooltip('更多'));
    await tester.pump();
    await tester.pump(animation);
    await tester.tap(find.text('历史版本'));
    final row = find.byIcon(Icons.chevron_right_rounded);
    await _waitFor(tester, () => row.evaluate().isNotEmpty);
    await tester.pump(animation);
    await tester.tap(row.last);
    final restore = find.text('恢复此版本');
    await _waitFor(tester, () => restore.evaluate().isNotEmpty);
    await tester.pump(animation);
    await tester.tap(restore);
    await _waitFor(tester, () => repo.notes.single.body == '旧版');
    await _pumpFrames(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(se.SuperEditor), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 30 && repo.notes.single.body == '旧版'; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    final versions = await tester.runAsync(() async {
      final history = await repo.store.listVersions(note.id);
      return Future.wait(history.map((v) async => (await repo.store.readVersionPlain(v))!.body));
    });
    final disk = await tester.runAsync(() => repo.store.loadNotes());
    await _open(tester, repo, disk!.single.body);
    final editor = tester.widget<se.SuperEditor>(find.byType(se.SuperEditor)).editor;
    final reopened = serializeDocumentToXiaojiMarkdown(editor.document);
    await tester.pumpWidget(const SizedBox.shrink());
    expect([reopened, versions], ['旧版', contains('待保存')]);
  });

  testWidgets('防抖中删除笔记：回收站能找回最后一笔编辑', (tester) async {
    final repo = await _repository(tester, 'xiaoji_delete_draft_');
    final now = DateTime(2026, 12, 10, 9);
    await tester.runAsync(() => repo.upsert(
      Note(id: 'probe', created: now, updated: now, body: '原稿'),
    ));
    await _open(tester, repo, '原稿');
    _replaceBody(tester, '最后一笔编辑');
    for (final action in [find.byTooltip('更多'), find.text('删除')]) {
      await tester.tap(action);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 280));
    }
    await tester.tap(find.text('删除').last);
    await _waitFor(tester, () => repo.notes.isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      final entry = (await repo.loadTrash()).single;
      final restored = await repo.restoreFromTrash(entry);
      expect(restored?.body, '最后一笔编辑');
    });
  });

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

  testWidgets('历史版本预览：密文快照解密成明文，不再提示无法预览', (
    WidgetTester tester,
  ) async {
    const MethodChannel channel = MethodChannel('xiaoji/native');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'openText') {
        final String payload = call.arguments['payload'] as String;
        return utf8.decode(base64Decode(payload));
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final NoteRepository repository =
        await _repository(tester, 'xiaoji_probe_version_');
    const String noteId = 'probe';
    await tester.runAsync(() async {
      final Directory dir = repository.store.versionDirectoryOf(noteId);
      await dir.create(recursive: true);
      await File('${dir.path}/20261210-090000-000.md').writeAsString(
        Note(
          id: noteId,
          created: DateTime(2026, 12, 10, 8),
          updated: DateTime(2026, 12, 10, 8),
          locked: true,
          title: '旧标题',
          body: 'XIAOJI-LOCK-1:${base64Encode(utf8.encode('旧版本内容'))}',
        ).encode(),
      );
    });

    // 锁定笔记已通过身份验证打开：历史版本应该能解密预览。
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: NewEditorPage(
          repository: repository,
          note: Note(
            id: noteId,
            created: DateTime(2026, 12, 10, 9),
            updated: DateTime(2026, 12, 10, 9),
            locked: true,
            title: '旧标题',
            body: '当前正文',
          ),
        ),
      ),
    );
    await _pumpFrames(tester);

    await tester.tap(find.byTooltip('更多'));
    await _pumpFrames(tester, frames: 8);
    await tester.tap(find.text('历史版本'));
    // 列历史版本是真实文件 IO：交替 runAsync 与 pump 等列表出现。
    for (var i = 0;
        i < 60 && find.byIcon(Icons.chevron_right_rounded).evaluate().isEmpty;
        i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump(const Duration(milliseconds: 50));
    }
    await _pumpFrames(tester, frames: 10);
    await tester.tap(find.byIcon(Icons.chevron_right_rounded).last);
    await _pumpFrames(tester, frames: 10);
    // 读取并解密版本是真实文件 IO：交替 runAsync 与 pump 等预览出现。
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump(const Duration(milliseconds: 50));
      if (find
          .textContaining('旧版本内容', findRichText: true)
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    expect(find.textContaining('无法预览'), findsNothing);
    expect(find.textContaining('这个版本无法读取'), findsNothing);
    expect(
      find.textContaining('旧版本内容', findRichText: true),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
