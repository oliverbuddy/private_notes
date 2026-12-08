import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_editor/super_editor.dart';
import 'package:xiaoji/data/note_repository.dart';
import 'package:xiaoji/data/note_store.dart';
import 'package:xiaoji/editor/lab/editor_request_handlers.dart';
import 'package:xiaoji/editor/lab/markdown_inline.dart';
import 'package:xiaoji/editor/lab/new_editor_page.dart';
import 'package:xiaoji/editor/lab/xiaoji_markdown.dart';
import 'package:xiaoji/models/note.dart';
import 'package:xiaoji/theme/app_theme.dart';

/// 手打块级 Markdown 标记（`# ` / `> ` / `- ` / `1. ` / 待办）的识别。
///
/// 竞品的共识是「标记 + 空格一敲完就成型」，标记字符不该留在正文里。
/// 这里覆盖纯函数规则、请求在真实编辑器上的执行结果，以及详情页的接线。
ReplaceNodeRequest _replaceIn(List<EditRequest> requests) =>
    requests.whereType<ReplaceNodeRequest>().single;

Future<void> _pumpFrames(WidgetTester tester, {int frames = 8}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  group('块级标记规则', () {
    ParagraphNode paragraph(String text) =>
        ParagraphNode(id: 'n', text: AttributedText(text));

    List<EditRequest>? match(TextNode node, {int? caret}) =>
        blockPrefixRequests(node: node, caret: caret ?? node.text.length);

    test('`# ` 到 `###### ` 分别变成一~六级标题', () {
      for (var level = 1; level <= 6; level++) {
        final TextNode node = paragraph('${'#' * level} ');
        final List<EditRequest>? requests = match(node);
        expect(requests, isNotNull, reason: 'level=$level');
        final DocumentNode replacement = _replaceIn(requests!).newNode;
        expect(replacement, isA<ParagraphNode>());
        expect(
          replacement.getMetadataValue(NodeMetadata.blockType),
          switch (level) {
            1 => header1Attribution,
            2 => header2Attribution,
            3 => header3Attribution,
            4 => header4Attribution,
            5 => header5Attribution,
            _ => header6Attribution,
          },
        );
        expect((replacement as ParagraphNode).text.toPlainText(), isEmpty);
      }
    });

    test('七个 `#` 不是标题', () {
      expect(match(paragraph('####### ')), isNull);
    });

    test('`> ` 变成引用', () {
      final DocumentNode replacement =
          _replaceIn(match(paragraph('> '))!).newNode;
      expect(
        replacement.getMetadataValue(NodeMetadata.blockType),
        blockquoteAttribution,
      );
    });

    test('`- ` / `* ` / `+ ` 变成无序列表', () {
      for (final String marker in <String>['- ', '* ', '+ ']) {
        final DocumentNode replacement =
            _replaceIn(match(paragraph(marker))!).newNode;
        expect(replacement, isA<ListItemNode>(), reason: marker);
        expect((replacement as ListItemNode).type, ListItemType.unordered);
        expect(replacement.text.toPlainText(), isEmpty);
      }
    });

    test('`1. ` / `3) ` 变成有序列表，起始编号沿用用户输入', () {
      final ListItemNode first =
          _replaceIn(match(paragraph('1. '))!).newNode as ListItemNode;
      expect(first.type, ListItemType.ordered);
      expect(first.metadata[kOrderedStartMetadata], isNull, reason: '1 不用记起始值');

      final ListItemNode third =
          _replaceIn(match(paragraph('3) '))!).newNode as ListItemNode;
      expect(third.type, ListItemType.ordered);
      expect(third.metadata[kOrderedStartMetadata], 3);
    });

    test('无序列表项里的 `[ ] ` / `[x] ` 变成待办', () {
      ListItemNode bullet(String text) =>
          ListItemNode.unordered(id: 'n', text: AttributedText(text));

      final TaskNode open =
          _replaceIn(match(bullet('[ ] '))!).newNode as TaskNode;
      expect(open.isComplete, isFalse);
      final TaskNode done =
          _replaceIn(match(bullet('[x] '))!).newNode as TaskNode;
      expect(done.isComplete, isTrue);
      // 有序列表里的 `[ ]` 不当待办：那里是正文。
      expect(
        match(ListItemNode.ordered(id: 'n', text: AttributedText('[ ] '))),
        isNull,
      );
    });

    test('普通正文、带正文的行、光标不在行尾都不改写', () {
      expect(match(paragraph('正文 ')), isNull);
      expect(match(paragraph('# 标题')), isNull);
      expect(match(paragraph('# '), caret: 1), isNull);
      expect(match(paragraph('')), isNull);
      // 只有一个标记、还没敲空格。
      expect(match(paragraph('#')), isNull);
    });

    test('已经在别的块里（标题 / 代码块）不再转换', () {
      final ParagraphNode heading = ParagraphNode(
        id: 'n',
        text: AttributedText('# '),
        metadata: const <String, dynamic>{
          NodeMetadata.blockType: header1Attribution,
        },
      );
      expect(match(heading), isNull);

      final ParagraphNode code = ParagraphNode(
        id: 'n',
        text: AttributedText('> '),
        metadata: const <String, dynamic>{
          NodeMetadata.blockType: codeAttribution,
        },
      );
      expect(match(code), isNull);
    });
  });

  group('在真实编辑器上执行', () {
    /// 把唯一一行改成 [marker]，光标放到行尾，返回编辑器。
    Editor setup(String marker) {
      final MutableDocument document = deserializeXiaojiMarkdown('正文');
      final MutableDocumentComposer composer = MutableDocumentComposer();
      final Editor editor =
          createXiaojiEditor(document: document, composer: composer);
      final ParagraphNode node = document.getNodeAt(0)! as ParagraphNode;
      document.replaceNodeById(
        node.id,
        ParagraphNode(id: node.id, text: AttributedText(marker)),
      );
      composer.setSelectionWithReason(
        DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: node.id,
            nodePosition: TextNodePosition(offset: marker.length),
          ),
        ),
      );
      final List<EditRequest>? requests = blockPrefixRequests(
        node: document.getNodeById(node.id)! as TextNode,
        caret: marker.length,
      );
      expect(requests, isNotNull, reason: marker);
      editor.execute(requests!);
      return editor;
    }

    test('`# ` → 一级标题，光标回到行首', () {
      final Editor editor = setup('# ');
      final MutableDocument document = editor.document;
      final DocumentNode first = document.getNodeAt(0)!;
      expect(first, isA<ParagraphNode>());
      expect(
        first.getMetadataValue(NodeMetadata.blockType),
        header1Attribution,
      );
      expect((first as TextNode).text.toPlainText(), isEmpty);

      final DocumentSelection selection = editor.composer.selection!;
      expect(selection.isCollapsed, isTrue);
      expect(selection.extent.nodeId, first.id);
      expect(
        (selection.extent.nodePosition as TextNodePosition).offset,
        0,
        reason: '光标要落在新块行首，用户接着输入就是标题内容',
      );
    });

    test('`- ` → 无序列表项', () {
      final MutableDocument document = setup('- ').document;
      expect(document.getNodeAt(0), isA<ListItemNode>());
      expect(
        (document.getNodeAt(0)! as ListItemNode).type,
        ListItemType.unordered,
      );
    });

    test('列表项里的 `[ ] ` → 待办', () {
      final MutableDocument document = deserializeXiaojiMarkdown('- 待办');
      final MutableDocumentComposer composer = MutableDocumentComposer();
      final Editor editor =
          createXiaojiEditor(document: document, composer: composer);
      final ListItemNode item = document.getNodeAt(0)! as ListItemNode;
      document.replaceNodeById(
        item.id,
        ListItemNode.unordered(
          id: item.id,
          text: AttributedText('[ ] '),
        ),
      );
      composer.setSelectionWithReason(
        DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: item.id,
            nodePosition: const TextNodePosition(offset: 4),
          ),
        ),
      );
      editor.execute(
        blockPrefixRequests(
          node: document.getNodeById(item.id)! as TextNode,
          caret: 4,
        )!,
      );

      final DocumentNode first = document.getNodeAt(0)!;
      expect(first, isA<TaskNode>());
      expect((first as TaskNode).isComplete, isFalse);
      expect(first.text.toPlainText(), isEmpty);
    });
  });

  group('详情页接线', () {
    /// 建一个真实临时目录上的仓库（widget 测试里的文件 I/O 要走 runAsync）。
    Future<NoteRepository> createRepository(WidgetTester tester) async {
      final Directory tempDir =
          Directory.systemTemp.createTempSync('xiaoji_prefix_page_');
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
            id: 'prefix',
            created: DateTime(2026, 12, 1, 9),
            updated: DateTime(2026, 12, 1, 9),
            body: 'x',
          ),
        );
      });
      return repository;
    }

    testWidgets('正文被改成 `- ` 后，详情页自动换成列表项', (
      WidgetTester tester,
    ) async {
      final NoteRepository repository = await createRepository(tester);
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

      // 走编辑命令改文档（等价于输入法提交），页面监听变化后应触发换块。
      final Editor editor =
          tester.widget<SuperEditor>(find.byType(SuperEditor).first).editor;
      final DocumentNode node = editor.document.getNodeAt(0)!;
      editor.execute(<EditRequest>[
        ReplaceNodeRequest(
          existingNodeId: node.id,
          newNode: ParagraphNode(
            id: node.id,
            text: AttributedText('- '),
          ),
        ),
        ChangeSelectionRequest(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: node.id,
              nodePosition: const TextNodePosition(offset: 2),
            ),
          ),
          SelectionChangeType.placeCaret,
          SelectionReason.userInteraction,
        ),
      ]);
      await _pumpFrames(tester, frames: 6);

      final DocumentNode first = editor.document.getNodeAt(0)!;
      expect(
        first,
        isA<ListItemNode>(),
        reason: '详情页没有把 `- ` 换成列表，实际类型：${first.runtimeType}',
      );
      expect((first as ListItemNode).type, ListItemType.unordered);
      expect(first.text.toPlainText(), isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });
  });
}
