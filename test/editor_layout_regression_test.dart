import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:super_editor/super_editor.dart';
import 'package:xiaoji/data/note_repository.dart';
import 'package:xiaoji/data/note_store.dart';
import 'package:xiaoji/editor/lab/caret_overlay.dart';
import 'package:xiaoji/editor/lab/editor_request_handlers.dart';
import 'package:xiaoji/editor/lab/list_style.dart';
import 'package:xiaoji/editor/lab/mobile_table.dart';
import 'package:xiaoji/editor/lab/new_editor_page.dart';
import 'package:xiaoji/editor/lab/xiaoji_markdown.dart';
import 'package:xiaoji/editor/markdown_toolbar.dart';
import 'package:xiaoji/editor/markdown_view.dart' show CodeBlockCardStyle;
import 'package:xiaoji/editor/note_image_share.dart';
import 'package:xiaoji/models/note.dart';
import 'package:xiaoji/theme/app_theme.dart';
import 'package:xiaoji/ui/attachment_preview_page.dart';
import 'package:xiaoji/ui/pressable.dart';
import 'package:xiaoji/ui/quote_block.dart';
import 'package:xiaoji/ui/tag_chip.dart';

/// 详情页排版与编辑语义的行为回归。
///
/// 覆盖本轮用户反馈的几类问题：
///  - 引用块末尾回车要继续引用，空行再回车才退出；
///  - 附件行（文本 + 卡片外观）回车/退格不能抛异常；
///  - 无序/有序/待办三类行的正文左缘一致；
///  - 空文档占位提示与光标同一行盒。
/// 1×1 透明 PNG：验证「真实可解码的图片」在越界路径下也不会被读取。
const String _tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
    'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

Future<void> _pumpFrames(WidgetTester tester, {int frames = 8}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

/// 建一个基于真实临时目录的仓库（widget 测试里文件 I/O 必须走 runAsync）。
Future<NoteRepository> _createRepository(
  WidgetTester tester,
  String prefix,
) async {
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

Widget _buildEditor(NoteRepository repository, Note note,
    {bool autoFocus = true, Brightness brightness = Brightness.light}) {
  return MaterialApp(
    theme: brightness == Brightness.dark ? AppTheme.dark() : AppTheme.light(),
    home: NewEditorPage(
      repository: repository,
      note: note,
      autoFocus: autoFocus,
    ),
  );
}

Note _note(String id, String body) {
  return Note(
    id: id,
    created: DateTime(2026, 11, 2, 10),
    updated: DateTime(2026, 11, 2, 10),
    body: body,
  );
}

void main() {
  group('新建待办预填', () {
    test('`- [ ] ` 解析成一个未完成的待办块', () {
      final MutableDocument document = deserializeXiaojiMarkdown('- [ ] ');

      final DocumentNode first = document.getNodeAt(0)!;
      expect(first, isA<TaskNode>(), reason: '预填内容必须直接成型为待办，不能是普通段落');
      expect((first as TaskNode).isComplete, isFalse);
    });
  });

  group('引用块回车续行', () {
    test('有内容的引用行末尾回车，新行仍然是引用', () {
      final MutableDocument document = deserializeXiaojiMarkdown('> 引用一行');
      final MutableDocumentComposer composer = MutableDocumentComposer();
      final Editor editor =
          createXiaojiEditor(document: document, composer: composer);
      final TextNode node = document.getNodeAt(0)! as TextNode;
      composer.setSelectionWithReason(
        DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: node.id,
            nodePosition: TextNodePosition(offset: node.text.length),
          ),
        ),
      );

      editor.execute(<EditRequest>[InsertNewlineAtCaretRequest()]);

      // 文档末尾始终有一个空段落（保证底部可点），所以看「引用行之后
      // 的第一个块」而不是总节点数。
      final DocumentNode second = document.getNodeAt(1)!;
      expect(
        second.getMetadataValue(NodeMetadata.blockType),
        blockquoteAttribution,
        reason: '末尾回车要把块类型带到新行，否则引用块从第二行就断掉',
      );
    });

    test('空引用行再回车，退出引用变成普通段落', () {
      final MutableDocument document = deserializeXiaojiMarkdown('> 引用一行');
      final MutableDocumentComposer composer = MutableDocumentComposer();
      final Editor editor =
          createXiaojiEditor(document: document, composer: composer);
      final TextNode node = document.getNodeAt(0)! as TextNode;

      // 先把这一行清空，模拟「用户在本行删光了内容」。
      composer.setSelectionWithReason(
        DocumentSelection(
          base: DocumentPosition(
            nodeId: node.id,
            nodePosition: const TextNodePosition(offset: 0),
          ),
          extent: DocumentPosition(
            nodeId: node.id,
            nodePosition: TextNodePosition(offset: node.text.length),
          ),
        ),
      );
      editor.execute(<EditRequest>[
        const DeleteSelectionRequest(TextAffinity.downstream),
      ]);

      editor.execute(<EditRequest>[InsertNewlineAtCaretRequest()]);

      final DocumentNode first = document.getNodeAt(0)!;
      expect(
        first.getMetadataValue(NodeMetadata.blockType),
        paragraphAttribution,
        reason: '空引用行回车应当退出引用',
      );
    });

    testWidgets('回车续行的两个引用段渲染成一整块（中间没有缝）', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_quote_merge_');
      await tester.pumpWidget(
        _buildEditor(repository, _note('quote', '> 引用一行')),
      );
      await _pumpFrames(tester, frames: 12);

      // 光标落到引用行末尾，回车续行（文档里变成两个相邻的引用段落）。
      final Rect textRect = tester.getRect(
        find.textContaining('引用一行', findRichText: true).first,
      );
      await tester.tapAt(Offset(textRect.right - 1, textRect.center.dy));
      await _pumpFrames(tester, frames: 6);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _pumpFrames(tester, frames: 8);

      final Finder quotes = find.byType(QuoteBlock);
      expect(quotes, findsNWidgets(2), reason: '回车后应有两个引用段落');
      final Rect first = tester.getRect(quotes.at(0));
      final Rect second = tester.getRect(quotes.at(1));
      expect(
        (second.top - first.bottom).abs(),
        lessThan(1),
        reason: '相邻引用段必须严丝合缝，否则看起来是两个独立引用框',
      );
    });

    testWidgets('嵌套引用按层级画竖条，回车续行继承层级', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_quote_depth_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('quote-depth', '> 外层\n> > 内层'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      final List<QuoteBlock> blocks =
          tester.widgetList<QuoteBlock>(find.byType(QuoteBlock)).toList();
      expect(blocks.length, 2, reason: '每行一个引用段落');
      expect(blocks[0].depth, 1);
      expect(blocks[1].depth, 2, reason: '`> >` 必须是两层，不能被压平');

      // 在内层行尾回车：新行必须还在第二层。
      final Rect inner = tester.getRect(
        find.textContaining('内层', findRichText: true).first,
      );
      await tester.tapAt(Offset(inner.right - 1, inner.center.dy));
      await _pumpFrames(tester, frames: 6);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _pumpFrames(tester, frames: 8);

      final List<QuoteBlock> after =
          tester.widgetList<QuoteBlock>(find.byType(QuoteBlock)).toList();
      expect(after.length, 3);
      expect(
        after[2].depth,
        2,
        reason: '回车续行要复制引用层级，否则下一行会悄悄掉回一层',
      );
    });
  });

  group('附件行编辑', () {
    testWidgets('附件行回车/退格不抛异常，也不丢附件文本', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_attach_');
      final Note note = _note('attach', '[a.pdf](assets/attach/a.pdf)');
      await tester.pumpWidget(_buildEditor(repository, note));
      await _pumpFrames(tester, frames: 12);

      // 光标默认落在附件行行首；回车拆行、退格删字都不应该让
      // BoxComponent 的位置类型冲突（历史 bug：每帧抛异常、页面卡死）。
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _pumpFrames(tester, frames: 6);
      expect(tester.takeException(), isNull);

      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await _pumpFrames(tester, frames: 6);
      expect(tester.takeException(), isNull);
    });

    testWidgets('数据目录之外的图片路径不读取，显示占位', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_image_guard_');
      // 在数据目录之外放一张**真实可解码**的图片：如果不做路径校验，
      // 详情页会把它读出来显示；校验后只能落到占位（alt 文字）。
      final Directory outside =
          Directory.systemTemp.createTempSync('xiaoji_img_outside_');
      addTearDown(() {
        if (outside.existsSync()) {
          outside.deleteSync(recursive: true);
        }
      });
      final File png = File(p.join(outside.path, 'tiny.png'))
        ..writeAsBytesSync(base64Decode(_tinyPngBase64));

      final Note note = _note('image-guard', '![越界图](${png.path})');
      await tester.pumpWidget(
        _buildEditor(repository, note, autoFocus: false),
      );
      await _pumpFrames(tester, frames: 12);
      // 让「读文件头拿尺寸」的异步任务跑完：越界路径应该直接失败。
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await _pumpFrames(tester, frames: 6);

      expect(
        find.text('越界图'),
        findsOneWidget,
        reason: '越界路径应退回占位图',
      );
      expect(
        find.byType(Image),
        findsNothing,
        reason: '不能真的去解码数据目录之外的图片',
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('正文并回标题', () {
    testWidgets('正文行首退格：带着正文并回上一行，且沿用上一行格式', (
      WidgetTester tester,
    ) async {
      final NoteRepository repository = await _createRepository(
        tester,
        'xiaoji_merge_header_',
      );
      await tester.pumpWidget(
        _buildEditor(repository, _note('merge', '# 标题\n正文')),
      );
      await _pumpFrames(tester, frames: 12);

      // 光标放到正文行首，退格并进上一行的标题。
      final Rect bodyRect = tester.getRect(find.text('正文', findRichText: true));
      await tester.tapAt(Offset(bodyRect.left + 1, bodyRect.center.dy));
      await _pumpFrames(tester, frames: 6);
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await _pumpFrames(tester, frames: 8);

      final SuperEditor editor = tester.widget<SuperEditor>(
        find.byType(SuperEditor).first,
      );
      // 正文文字整体上移，并入上一行；格式沿用上一行的标题。
      expect(editor.editor.document.nodeCount, 2);
      final DocumentNode merged = editor.editor.document.getNodeAt(0)!;
      expect(
        merged.getMetadataValue(NodeMetadata.blockType),
        header1Attribution,
        reason: '合并后沿用上一行的标题格式',
      );
      expect((merged as ParagraphNode).text.toPlainText(), '标题正文');
      final selection = editor.editor.composer.selection;
      expect(selection, isNotNull);
      expect(selection!.extent.nodeId, merged.id);
      expect(
        (selection.extent.nodePosition as TextNodePosition).offset,
        2,
        reason: '光标停在拼接处，继续退格从上一行末尾往前删',
      );
      expect(tester.takeException(), isNull);

      // 收尾：把 super_editor 点击后启动的「自动隐藏手柄」计时器跑完。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('手机输入法链路（DeleteUpstreamAtBeginningOfNodeRequest）同样并回上一行', (
      WidgetTester tester,
    ) async {
      final NoteRepository repository = await _createRepository(
        tester,
        'xiaoji_ime_merge_',
      );
      await tester.pumpWidget(
        _buildEditor(repository, _note('ime_merge', '# 标题\n正文')),
      );
      await _pumpFrames(tester, frames: 12);

      final SuperEditor widget = tester.widget<SuperEditor>(
        find.byType(SuperEditor).first,
      );
      final Editor editor = widget.editor;
      final DocumentNode body = editor.document.getNodeAt(1)!;

      // 手机输入法在正文行首退格时发的就是这条请求。
      editor.execute(<EditRequest>[
        ChangeSelectionRequest(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: body.id,
              nodePosition: const TextNodePosition(offset: 0),
            ),
          ),
          SelectionChangeType.placeCaret,
          SelectionReason.userInteraction,
        ),
        DeleteUpstreamAtBeginningOfNodeRequest(body),
      ]);
      await _pumpFrames(tester, frames: 6);

      final ParagraphNode merged =
          editor.document.getNodeAt(0)! as ParagraphNode;
      expect(
        merged.getMetadataValue(NodeMetadata.blockType),
        header1Attribution,
        reason: '合并后沿用上一行的标题格式',
      );
      expect(merged.text.toPlainText(), '标题正文');
      final DocumentSelection? selection = editor.composer.selection;
      expect(selection, isNotNull);
      expect(selection!.extent.nodeId, merged.id);
      expect(
        (selection.extent.nodePosition as TextNodePosition).offset,
        2,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('行首收到「删一个字符」请求时同样并入上一行，不吞手势', (
      WidgetTester tester,
    ) async {
      final NoteRepository repository = await _createRepository(
        tester,
        'xiaoji_char_backspace_',
      );
      await tester.pumpWidget(
        _buildEditor(repository, _note('char_backspace', '# 标题\n正文')),
      );
      await _pumpFrames(tester, frames: 12);

      final SuperEditor widget = tester.widget<SuperEditor>(
        find.byType(SuperEditor).first,
      );
      final Editor editor = widget.editor;
      final DocumentNode body = editor.document.getNodeAt(1)!;

      editor.execute(<EditRequest>[
        ChangeSelectionRequest(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: body.id,
              nodePosition: const TextNodePosition(offset: 0),
            ),
          ),
          SelectionChangeType.placeCaret,
          SelectionReason.userInteraction,
        ),
        const DeleteUpstreamCharacterRequest(),
      ]);
      await _pumpFrames(tester, frames: 6);

      final ParagraphNode merged =
          editor.document.getNodeAt(0)! as ParagraphNode;
      expect(
        merged.getMetadataValue(NodeMetadata.blockType),
        header1Attribution,
        reason: '行首退格应并入上一行并沿用其标题格式',
      );
      expect(merged.text.toPlainText(), '标题正文');
      final DocumentSelection? selection = editor.composer.selection;
      expect(selection, isNotNull);
      expect(selection!.extent.nodeId, merged.id);
      expect(
        (selection.extent.nodePosition as TextNodePosition).offset,
        2,
        reason: '光标停在拼接处',
      );
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('撤销与重做', () {
    testWidgets('多次行首合并后连续撤销：文档回到打开时状态，且不抛异常', (
      WidgetTester tester,
    ) async {
      final NoteRepository repository = await _createRepository(
        tester,
        'xiaoji_undo_merge_',
      );
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('undo_merge', '# 标题\n\n正文一\n\n正文二\n\n正文三'),
        ),
      );
      await _pumpFrames(tester, frames: 12);

      final SuperEditor widget = tester.widget<SuperEditor>(
        find.byType(SuperEditor).first,
      );
      final Editor editor = widget.editor;
      List<String> snapshot() => editor.document
          .map((DocumentNode node) =>
              '${node.getMetadataValue(NodeMetadata.blockType)}:'
              '${node is TextNode ? node.text.toPlainText() : node.runtimeType}')
          .toList();
      final List<String> opened = snapshot();

      // 连续两次行首合并（与手机输入法同一条请求）。
      void mergeAt(int index) {
        final DocumentNode node = editor.document.getNodeAt(index)!;
        editor.execute(<EditRequest>[
          ChangeSelectionRequest(
            DocumentSelection.collapsed(
              position: DocumentPosition(
                nodeId: node.id,
                nodePosition: const TextNodePosition(offset: 0),
              ),
            ),
            SelectionChangeType.placeCaret,
            SelectionReason.userInteraction,
          ),
          DeleteUpstreamAtBeginningOfNodeRequest(node),
        ]);
      }

      mergeAt(2);
      await _pumpFrames(tester, frames: 4);
      mergeAt(2);
      await _pumpFrames(tester, frames: 4);
      expect(snapshot(), isNot(opened), reason: '两次合并后文档应已改变');

      // 撤销两次必须逐条还原成打开时的内容。此前解析后的后处理节点不在
      // 撤销基线上，重放会失效，并把选区留在已删除的节点上 —— 内核每帧
      // 校正光标可见性时抛空指针，页面白屏（用户反馈「撤销无效且白屏」）。
      for (int i = 0; i < 2; i++) {
        editor.undo();
        await _pumpFrames(tester, frames: 4);
      }
      expect(snapshot(), opened, reason: '撤销要能逐条还原到打开时的文档');
      expect(tester.takeException(), isNull, reason: '撤销后不能每帧抛异常');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('撤销可用态', () {
    testWidgets('空笔记只落了光标时撤销不亮，输入后亮、撤销后还原亮', (
      WidgetTester tester,
    ) async {
      final NoteRepository repository = await _createRepository(
        tester,
        'xiaoji_undo_state_',
      );
      await tester.pumpWidget(
        _buildEditor(repository, _note('undo_state', '')),
      );
      await _pumpFrames(tester, frames: 12);

      MarkdownToolbar toolbar() =>
          tester.widget<MarkdownToolbar>(find.byType(MarkdownToolbar));
      final Editor editor = tester
          .widget<SuperEditor>(find.byType(SuperEditor).first)
          .editor;

      // 新建笔记会自动落一次光标，内核把它也记成可撤销事务。没有内容改动时
      // 按钮不能点亮：亮着却点了没变化，就是用户反馈的「撤销无效」。
      expect(toolbar().canUndo, isFalse);
      expect(toolbar().canRedo, isFalse);

      editor.execute(<EditRequest>[
        const InsertPlainTextAtCaretRequest('x'),
      ]);
      await _pumpFrames(tester, frames: 4);
      expect(toolbar().canUndo, isTrue);

      editor.undo();
      await _pumpFrames(tester, frames: 4);
      expect(toolbar().canUndo, isFalse);
      expect(toolbar().canRedo, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('工具条撤销/还原配色', () {
    /// 直接渲染工具条按钮行，取撤销/还原两个图标（未做 alpha 合成）的颜色。
    Future<List<Color>> historyIconColors(
      WidgetTester tester, {
      required Brightness brightness,
      required bool canUndo,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: brightness == Brightness.dark
              ? AppTheme.dark()
              : AppTheme.light(),
          home: Scaffold(
            body: MarkdownToolbar(
              onCommand: (MarkdownCommand _) {},
              onAttachAction: (MarkdownAttachAction _) {},
              onHideKeyboard: () {},
              panel: MarkdownToolbarPanel.none,
              onPanelToggle: (MarkdownToolbarPanel _) {},
              onUndo: () {},
              onRedo: () {},
              canUndo: canUndo,
            ),
          ),
        ),
      );
      await tester.pump();
      return <Color>[
        tester.widget<Icon>(find.byIcon(Icons.u_turn_left_rounded)).color!,
        tester.widget<Icon>(find.byIcon(Icons.u_turn_right_rounded)).color!,
      ];
    }

    /// 图标色与工具条底色合成后的实际观感亮度。
    double onToolbarLuminance(Color color, AppColors colors) =>
        Color.alphaBlend(color, colors.page).computeLuminance();

    testWidgets('深色下可用态与置灰态要拉开差距，一眼能看出能不能点', (
      WidgetTester tester,
    ) async {
      final List<Color> disabled = await historyIconColors(
        tester,
        brightness: Brightness.dark,
        canUndo: false,
      );
      final List<Color> enabled = await historyIconColors(
        tester,
        brightness: Brightness.dark,
        canUndo: true,
      );

      // 此前深色置灰用 tertiary(#8E97A4)，与可用态亮度几乎一样，
      // 用户看不出撤销/还原是否可点。置灰必须显著暗于可用态。
      expect(
        onToolbarLuminance(disabled[0], AppColors.dark),
        lessThan(onToolbarLuminance(enabled[0], AppColors.dark) * 0.5),
        reason: '深色置灰态要明显暗于可用态',
      );
      expect(
        onToolbarLuminance(enabled[0], AppColors.dark),
        greaterThan(0.35),
        reason: '可用态在深色底上要足够亮',
      );
      expect(disabled[1], disabled[0], reason: '不可用的还原按钮同为置灰色');
    });

    testWidgets('浅色维持原配色：可用态正文色、置灰态 tertiary', (
      WidgetTester tester,
    ) async {
      final List<Color> disabled = await historyIconColors(
        tester,
        brightness: Brightness.light,
        canUndo: false,
      );
      final List<Color> enabled = await historyIconColors(
        tester,
        brightness: Brightness.light,
        canUndo: true,
      );
      expect(disabled[0], AppColors.light.tertiary);
      expect(enabled[0], AppColors.light.text.withValues(alpha: 0.72));
    });
  });

  group('标题回车换行', () {
    testWidgets('标题末尾回车：新起一行是正文，光标保持整行高度', (
      WidgetTester tester,
    ) async {
      final NoteRepository repository = await _createRepository(
        tester,
        'xiaoji_heading_enter_',
      );
      await tester.pumpWidget(
        _buildEditor(repository, _note('heading_enter', '# 标题')),
      );
      await _pumpFrames(tester, frames: 12);

      // 光标放到标题末尾再回车。
      final Rect titleRect =
          tester.getRect(find.text('标题', findRichText: true));
      await tester.tapAt(Offset(titleRect.right - 1, titleRect.center.dy));
      await _pumpFrames(tester, frames: 6);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _pumpFrames(tester, frames: 8);

      final SuperEditor editor = tester.widget<SuperEditor>(
        find.byType(SuperEditor).first,
      );
      final DocumentNode newNode = editor.editor.document.getNodeAt(1)!;
      expect(
        newNode.getMetadataValue(NodeMetadata.blockType),
        paragraphAttribution,
        reason: '标题末尾回车应新起一个正文段落，不能还是标题',
      );
      final DocumentSelection? selection = editor.editor.composer.selection;
      expect(selection, isNotNull);
      expect(selection!.extent.nodeId, newNode.id, reason: '光标落在新行');

      // 新行不能被「标题旁空行」的压缩行高影响，否则只有 4dp 高。
      final Rect caret = tester.getRect(find.byKey(xiaojiCaretKey));
      expect(
        caret.height,
        greaterThan(12),
        reason: '光标必须保持整行高度，不能缩成 4dp 细线',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('标题降级为正文', () {
    testWidgets('退格把标题变成正文后，行高与上下间距跟普通正文一致', (
      WidgetTester tester,
    ) async {
      final NoteRepository repository = await _createRepository(
        tester,
        'xiaoji_demote_',
      );
      // 标题行会各自成块，最后一行是正文。
      await tester.pumpWidget(
        _buildEditor(repository, _note('demote', '# 一级\n## 二级\n正文一')),
      );
      await _pumpFrames(tester, frames: 12);

      final SuperEditor widget = tester.widget<SuperEditor>(
        find.byType(SuperEditor).first,
      );
      final Editor editor = widget.editor;
      final DocumentNode h2Node = editor.document.getNodeAt(1)!;
      editor.execute(<EditRequest>[
        ChangeSelectionRequest(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: h2Node.id,
              nodePosition: const TextNodePosition(offset: 0),
            ),
          ),
          SelectionChangeType.placeCaret,
          SelectionReason.userInteraction,
        ),
        DeleteUpstreamAtBeginningOfNodeRequest(h2Node),
      ]);
      await _pumpFrames(tester, frames: 8);

      final DocumentNode demoted = editor.document.getNodeAt(1)!;
      expect(
        demoted.getMetadataValue(NodeMetadata.blockType),
        paragraphAttribution,
        reason: '行首退格应把标题降级成正文',
      );

      final Rect h1 = tester.getRect(find.text('一级', findRichText: true));
      final Rect h2 = tester.getRect(find.text('二级', findRichText: true));
      final Rect body = tester.getRect(find.text('正文一', findRichText: true));

      expect(
        h2.height,
        closeTo(body.height, 1),
        reason: '降级后的行盒高度要和普通正文一致',
      );
      expect(
        h2.top - h1.bottom,
        closeTo(12, 2),
        reason: '降级后与上方标题的间距要和正文段间距一致，不能贴住上一行',
      );
      expect(
        body.top - h2.bottom,
        closeTo(12, 2),
        reason: '降级后与下方正文的间距同样保持正文段间距',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('段落间距往返', () {
    test('相邻段落存盘重读后仍是独立段落，不会并成一段', () {
      final MutableDocument document = MutableDocument(
        nodes: <DocumentNode>[
          ParagraphNode(id: 'p1', text: AttributedText('第一段')),
          ParagraphNode(id: 'p2', text: AttributedText('第二段')),
          ParagraphNode(id: 'p3', text: AttributedText('第三段')),
        ],
      );
      final MutableDocument back = deserializeXiaojiMarkdown(
        serializeDocumentToXiaojiMarkdown(document),
      );
      expect(
        back.nodeCount,
        4,
        reason: '三段正文 + 末尾空段落',
      );
      expect(
        back.map((DocumentNode node) =>
            node is TextNode ? node.text.toPlainText() : null).toList(),
        <String?>['第一段', '第二段', '第三段', ''],
      );
    });

    testWidgets('重开笔记后相邻段落保留 12 的段间距', (WidgetTester tester) async {
      final NoteRepository repository = await _createRepository(
        tester,
        'xiaoji_paragraph_gap_',
      );
      await tester.pumpWidget(
        _buildEditor(repository, _note('paragraph_gap', '第一段\n第二段')),
      );
      await _pumpFrames(tester, frames: 12);

      final Rect first = tester.getRect(find.text('第一段', findRichText: true));
      final Rect second = tester.getRect(find.text('第二段', findRichText: true));
      expect(
        second.top - first.bottom,
        closeTo(12, 2),
        reason: '相邻段落要有段间距；并成一段后这里会变成 0',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('锁定笔记标题', () {
    const MethodChannel channel = MethodChannel('xiaoji/native');

    setUp(() {
      // 测试环境没有 Keystore：只要保证加密/解密通道能返回即可。
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
        if (call.method == 'sealText') {
          return 'cipher';
        }
        if (call.method == 'openText') {
          return '机密正文改';
        }
        return null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    testWidgets('编辑锁定笔记后返回列表，明文标题保留并跟随首行', (
      WidgetTester tester,
    ) async {
      final NoteRepository repository = await _createRepository(
        tester,
        'xiaoji_locked_title_',
      );
      final Note locked = Note(
        id: '20261122-0900-lock',
        created: DateTime(2026, 11, 22, 9),
        updated: DateTime(2026, 11, 22, 9),
        locked: true,
        title: '机密正文',
        body: '机密正文',
      );
      await tester.runAsync(() => repository.upsert(locked));

      await tester.pumpWidget(_buildEditor(repository, locked));
      await _pumpFrames(tester, frames: 12);

      // 改首行，等 800ms 防抖保存落盘。
      final Editor editor = tester
          .widget<SuperEditor>(find.byType(SuperEditor).first)
          .editor;
      final TextNode first = editor.document.getNodeAt(0)! as TextNode;
      editor.execute(<EditRequest>[
        ChangeSelectionRequest(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: first.id,
              nodePosition: TextNodePosition(offset: first.text.length),
            ),
          ),
          SelectionChangeType.placeCaret,
          SelectionReason.userInteraction,
        ),
        const InsertPlainTextAtCaretRequest('改'),
      ]);
      await tester.pump(const Duration(milliseconds: 900));
      // 真实文件 IO 只在 runAsync 里推进：交替让事件循环跑一段、再把
      // 回调冲进 fake 队列，直到落盘完成。
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (repository.notes.single.title == '机密正文改') {
          break;
        }
      }

      final Note saved = repository.notes.single;
      expect(saved.locked, isTrue);
      expect(
        saved.title,
        '机密正文改',
        reason: '保存时丢掉 title 会让列表退回「已锁定」，重启靠迁移才恢复',
      );
      // 磁盘上的 frontmatter 也要有明文标题，否则重启后同样丢失；
      // 正文部分必须仍是密文。
      final String raw =
          File(repository.store.pathFor(saved)).readAsStringSync();
      expect(raw, contains('title: 机密正文改'));
      expect(raw, contains(Note.lockEnvelopePrefix));
      expect(raw.split('---').last, isNot(contains('机密正文改')));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('键盘收起后的滚动', () {
    testWidgets('收起键盘窗口内立刻滑动，不会被 600ms 计时器拽回收起位置', (
      WidgetTester tester,
    ) async {
      final NoteRepository repository = await _createRepository(
        tester,
        'xiaoji_ime_scroll_',
      );
      final Note note = _note(
        'ime_scroll',
        List<String>.generate(
          60,
          (int i) => '第 $i 段正文内容，用来撑出可滚动高度。',
        ).join('\n'),
      );

      Widget buildWithIme(double ime) {
        final MediaQueryData base = MediaQueryData.fromView(tester.view);
        return MaterialApp(
          theme: AppTheme.light(),
          home: MediaQuery(
            data: base.copyWith(viewInsets: EdgeInsets.only(bottom: ime)),
            child: NewEditorPage(
              repository: repository,
              note: note,
              autoFocus: false,
            ),
          ),
        );
      }

      await tester.pumpWidget(buildWithIme(300));
      await _pumpFrames(tester, frames: 12);

      ScrollPosition position() {
        return tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: find.byType(SuperEditor),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
      }

      position().jumpTo(200);
      await tester.pump();

      // 键盘收起：进入保持视觉位置的窗口，锚点就是当前 200。
      await tester.pumpWidget(buildWithIme(0));
      await tester.pump();

      // 收起过程中立刻上滑（用户接管滚动）。
      await tester.drag(find.byType(NewEditorPage), const Offset(0, -120));
      await tester.pump();
      final double afterDrag = position().pixels;
      expect(
        afterDrag,
        greaterThan(240),
        reason: '拖动必须真的改变了滚动位置，否则这条用例没覆盖到场景',
      );

      // 窗口结束：修复前计时器会无条件还原到锚点（表现为回滚一下）。
      await tester.pump(const Duration(milliseconds: 700));
      expect(
        position().pixels,
        greaterThanOrEqualTo(afterDrag - 2),
        reason: '用户已经接管滚动，600ms 后不能再把页面拽回收起前的位置',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('详情页性能', () {
    testWidgets('页面重建复用同一份样式表，不触发整篇重新排版', (WidgetTester tester) async {
      final NoteRepository repository = await _createRepository(
        tester,
        'xiaoji_style_cache_',
      );
      await tester.pumpWidget(
        _buildEditor(repository, _note('style_cache', '正文')),
      );
      await _pumpFrames(tester, frames: 12);

      final Stylesheet before =
          tester.widget<SuperEditor>(find.byType(SuperEditor).first).stylesheet;

      // 输入文字后，800ms 的自动保存会 setState 刷新标题栏时间；
      // 之前每次 setState 都会新建样式表，super_editor 因此重建 presenter
      // 并重新排版整篇文档（长文滚动时表现为「偶尔卡一下」）。
      final Rect rect = tester.getRect(find.text('正文', findRichText: true));
      await tester.tapAt(Offset(rect.right - 1, rect.center.dy));
      await _pumpFrames(tester, frames: 4);
      tester.testTextInput.enterText('正文改');
      await tester.pump(const Duration(milliseconds: 900));

      final Stylesheet after =
          tester.widget<SuperEditor>(find.byType(SuperEditor).first).stylesheet;
      expect(
        identical(before, after),
        isTrue,
        reason: '样式输入没变时必须复用同一实例，否则整篇文档会重新排版',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('列表记号对齐', () {
    testWidgets('无序 / 有序 / 待办三类行的正文左缘一致', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_list_');
      final Note note = _note('lists', '- 无序\n1. 有序\n- [ ] 待办');
      await tester.pumpWidget(_buildEditor(repository, note));
      await _pumpFrames(tester, frames: 12);

      final List<double> textLefts = <double>[];
      for (final String label in <String>['无序', '有序', '待办']) {
        final Finder textFinder =
            find.textContaining(label, findRichText: true);
        expect(textFinder, findsWidgets, reason: '找不到列表行「$label」');
        textLefts.add(tester.getTopLeft(textFinder.first).dx);
      }

      // 三类行的正文起点必须一样；容差留给字体度量取整。
      for (final double left in textLefts) {
        expect(
          left,
          closeTo(textLefts.first, 0.5),
          reason: '无序/有序/待办的正文左缘不一致：$textLefts',
        );
      }
      // 记号列宽不能是 0：官方任务缩进在 indent=0 时返回 0，正文会贴到行首。
      expect(
        textLefts.first,
        greaterThan(AppSpace.page + AppListMarker.columnWidth),
      );
    });
  });

  group('块间空行与末尾空白', () {
    test('附件与图片之间的空行，存盘再读仍然保留', () {
      const String body = '[a.pdf](assets/n/a.pdf)\n\n![](assets/n/1.jpg)';
      final MutableDocument first = deserializeXiaojiMarkdown(body);

      expect(
        first.getNodeAt(1),
        isA<ParagraphNode>(),
        reason: '空行要解析成一个空段落，否则详情页里直接消失',
      );
      expect((first.getNodeAt(1)! as TextNode).text.isEmpty, isTrue);

      // 再序列化 → 再解析，空行仍然在（往返稳定）。
      final String saved = serializeDocumentToXiaojiMarkdown(first);
      expect(saved, contains('\n\n'));
      final MutableDocument second = deserializeXiaojiMarkdown(saved);
      expect((second.getNodeAt(1)! as TextNode).text.isEmpty, isTrue);
      expect(serializeDocumentToXiaojiMarkdown(second), saved);
    });

    test('末尾块是图片时，文档尾部仍有一个可落光标的空段落', () {
      final MutableDocument document =
          deserializeXiaojiMarkdown('![](assets/n/1.jpg)');
      final DocumentNode last = document.getNodeAt(document.nodeCount - 1)!;
      expect(last, isA<ParagraphNode>());
      expect((last as TextNode).text.isEmpty, isTrue);

      // 这个空段落只是编辑期的便利，不写盘。
      final String saved = serializeDocumentToXiaojiMarkdown(document);
      expect(saved, '![](assets/n/1.jpg)');
    });
  });

  group('空文档占位', () {
    testWidgets('占位提示与光标在同一行盒内，左缘一致', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);

      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_empty_');
      await tester.pumpWidget(_buildEditor(repository, _note('empty', '')));
      await _pumpFrames(tester, frames: 12);

      final Rect placeholder = tester.getRect(find.text('开始记录…'));
      final Finder caretFinder = find.byKey(xiaojiCaretKey);
      expect(caretFinder, findsOneWidget);
      final Rect caret = tester.getRect(caretFinder);

      expect(caret.left, closeTo(placeholder.left, 0.5));
      expect(caret.top, greaterThanOrEqualTo(placeholder.top - 0.5));
      expect(caret.bottom, lessThanOrEqualTo(placeholder.bottom + 0.5));
      // 光标高度按字号收，不能是整行行盒（26dp）。
      expect(caret.height, lessThan(placeholder.height));
      expect(caret.width, closeTo(1.0, 0.01));
    });
  });

  group('表格渲染', () {
    testWidgets('表格节点渲染成网格，不落到未知块', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_table_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('table', '| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      // 手机端表格已换成「单元格文本可选中」的自定义组件，不再走内核
      // 的整表块选中（MarkdownTableComponent）。
      expect(find.byType(MobileTable), findsOneWidget);
      expect(find.byType(SelectionArea), findsOneWidget);
      expect(find.textContaining('苹果', findRichText: true), findsOneWidget);
      expect(find.byType(UnknownComponent), findsNothing);
    });

    testWidgets('点表格不移动文档光标，长按选单元格不滚走', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_table_touch_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note(
            'table-touch',
            '开头一段。\n\n| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |\n\n结尾一段。',
          ),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      final Finder cell = find.textContaining('苹果', findRichText: true);
      final Finder caret = find.byKey(xiaojiCaretKey);
      final Rect? caretBefore =
          caret.evaluate().isEmpty ? null : tester.getRect(caret);
      final double topBefore = tester.getRect(cell).top;

      await tester.tap(cell);
      await tester.pumpAndSettle();
      // 点单元格现在会打开编辑弹层：先收起，再继续验证「点表格不动光标」。
      expect(find.text('保存'), findsOneWidget, reason: '点格子应打开单元格编辑弹层');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      final Rect? caretAfter =
          caret.evaluate().isEmpty ? null : tester.getRect(caret);
      expect(
        caretAfter?.top,
        caretBefore?.top,
        reason: '点表格不应把光标落到表格下方（随后会自动滚动）',
      );

      await tester.longPress(cell);
      await tester.pump(const Duration(milliseconds: 700));
      expect(
        tester.getRect(cell).top,
        closeTo(topBefore, 0.5),
        reason: '长按选单元格文本时页面不应滚动',
      );
      // 表格用的是小记自定义的选区菜单，不是系统默认弹窗。
      final Finder menu =
          find.byKey(const ValueKey<String>('table-selection-menu'));
      expect(menu, findsOneWidget);

      // 菜单必须贴着选区的小胶囊，不能被拉满整屏（SelectableRegion 的自定义
      // 菜单被直接塞进根 Overlay，裸 Widget 会撑满屏幕）。
      final Size screen =
          tester.view.physicalSize / tester.view.devicePixelRatio;
      final Rect menuRect = tester.getRect(menu);
      expect(menuRect.width, lessThan(screen.width * 0.8));
      expect(menuRect.height, lessThan(120));
      expect(menuRect.left, greaterThanOrEqualTo(0));
      expect(menuRect.right, lessThanOrEqualTo(screen.width));

      // 按钮文字不能继承 WidgetsApp 的错误文本样式（等宽 48px + 黄色下划线），
      // 那是 Overlay 分支没有 Material 祖先时的默认 DefaultTextStyle。
      final BuildContext labelContext = tester.element(
        find.descendant(of: menu, matching: find.byType(Text)).first,
      );
      final DefaultTextStyle inherited = DefaultTextStyle.of(labelContext);
      expect(
        inherited.style.decoration?.contains(TextDecoration.underline) ?? false,
        isFalse,
        reason: '文字不能继承 WidgetsApp 错误样式里的黄色下划线',
      );
      expect(inherited.style.fontSize, lessThanOrEqualTo(16));
      expect(
        find.descendant(of: menu, matching: find.byType(Material)),
        findsWidgets,
        reason: '胶囊要自带 Material，否则 InkWell 与 DefaultTextStyle 都拿不到',
      );
    });

    testWidgets('点单元格改字并保存，改动写回 Markdown', (
      WidgetTester tester,
    ) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_table_edit_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('table-edit', '| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      await tester.tap(find.textContaining('苹果', findRichText: true));
      await tester.pumpAndSettle();
      expect(find.text('第 2 行 · 第 1 列'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '香蕉');
      await tester.pump();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      expect(find.textContaining('香蕉', findRichText: true), findsOneWidget);
      expect(find.textContaining('苹果', findRichText: true), findsNothing);
    });

    testWidgets('表格单元格弹层在键盘弹出时不被遮挡', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_table_keyboard_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('table-kb', '| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      await tester.tap(find.textContaining('苹果', findRichText: true));
      await tester.pumpAndSettle();
      expect(find.text('第 2 行 · 第 1 列'), findsOneWidget);

      // 模拟弹出 300dp 高的输入法：默认底部弹层会被盖住，输入框必须整体
      // 顶到键盘上沿之上。
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final Rect field = tester.getRect(find.byType(TextField));
      expect(
        field.bottom,
        lessThanOrEqualTo(640 - 300),
        reason: '单元格输入框不能被输入法挡住',
      );
      Rect button(String label) =>
          tester.getRect(find.widgetWithText(AppPressable, label));
      expect(button('保存').height, closeTo(field.height, 0.5));
      for (final (width, scale) in [(360.0, 1.0), (320.0, 1.3), (412.0, 1.5)]) {
        tester.view.physicalSize = Size(width, 640);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await tester.pumpAndSettle();
        final input = tester.getRect(find.byType(TextField));
        final save = button('保存');
        expect(save.center.dy, closeTo(input.center.dy, 0.5));
        for (final label in ['取消', '删除表格', '删除行', '删除列']) {
          expect(button(label).center.dx, closeTo(save.center.dx, 0.5));
        }
        for (final row in [
          ['上方插入行', '下方插入行', '删除行'],
          ['左侧插入列', '右侧插入列', '删除列'],
        ]) {
          final cells = row.map(button).toList();
          expect(cells.first.left, closeTo(input.left, 0.5));
          expect(cells[1].right, closeTo(input.right, 0.5));
          expect(cells.last.right, closeTo(save.right, 0.5));
          expect(cells.first.width, closeTo(cells[1].width, 0.5));
          expect(cells.map((cell) => cell.center.dy),
              everyElement(closeTo(cells.first.center.dy, 0.5)));
          expect(cells.last.bottom, lessThanOrEqualTo(640 - 300));
        }
      }
      // 紧凑布局：整张弹层收在键盘上沿之上，标题不贴屏幕顶，
      // 「删除表格」等次要操作也能直接看到、不用先滚动。
      expect(
        tester.getTopLeft(find.text('第 2 行 · 第 1 列')).dy,
        greaterThan(60),
        reason: '弹层应收紧到键盘上沿附近，不能顶到状态栏',
      );
      expect(
        tester.getRect(find.text('删除表格')).bottom,
        lessThanOrEqualTo(640 - 300),
        reason: '删除表格应与输入框同屏可见，不需要滚动',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('弹层里插入行：表格结构真的变了', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_table_row_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('table-row', '| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      // 原数据在第 2 行；在它上方插一行后应该被顶到第 3 行。
      await tester.tap(find.textContaining('苹果', findRichText: true));
      await tester.pumpAndSettle();
      expect(find.text('第 2 行 · 第 1 列'), findsOneWidget);
      await tester.tap(find.text('上方插入行'));
      await tester.pumpAndSettle();

      await tester.tap(find.textContaining('苹果', findRichText: true));
      await tester.pumpAndSettle();
      expect(
        find.text('第 3 行 · 第 1 列'),
        findsOneWidget,
        reason: '上方插入一行后，原数据行必须整体下移',
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    });
  });

  group('标签行', () {
    testWidgets('标签在正文下方左侧；点标签行空白也能打开弹层', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_tag_bar_');
      final DateTime time = DateTime(2026, 11, 2, 10);
      await tester.pumpWidget(
        _buildEditor(
          repository,
          Note(
            id: 'tag-bar',
            created: time,
            updated: time,
            tags: const <String>['读书'],
            body: '正文一段。',
          ),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      final Finder chip = find.byType(TagChip);
      expect(chip, findsOneWidget, reason: '标签行要显示已有标签');
      final Rect chipRect = tester.getRect(chip);
      // 标签回到底部左侧：正文视口在标签上方结束，不再占正文区域。
      final Rect bodyRect = tester.getRect(
        find.textContaining('正文一段', findRichText: true),
      );
      expect(
        chipRect.top,
        greaterThan(bodyRect.bottom),
        reason: '标签行要在正文下方，不能压住正文',
      );
      // 左侧的标签入口图标在 chip 之前，说明整行从左边开始排。
      // 顶栏也有一个 sell 图标（22），这里按尺寸取标签行里那一枚（14）。
      final Finder tagIcon = find.byWidgetPredicate(
        (Widget widget) =>
            widget is Icon &&
            widget.icon == Icons.sell_outlined &&
            widget.size == AppIcon.chip,
      );
      expect(tagIcon, findsOneWidget);
      final Rect iconRect = tester.getRect(tagIcon);
      expect(
        iconRect.right,
        lessThanOrEqualTo(chipRect.left),
        reason: '标签行要从左侧排起，图标在胶囊前面',
      );
      // 点 chip 右侧的空白：以前这里是死区（点不动），现在与点 chip 一样
      // 打开标签弹层。位置取 chip 右缘 +40，保证落在标签行内（宽屏时
      // 标签行跟随版心居中，不能直接按屏幕右缘算）。
      await tester.tapAt(Offset(chipRect.right + 40, chipRect.center.dy));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(
        find.text('输入新标签，回车添加'),
        findsOneWidget,
        reason: '标签行空白也要能打开编辑弹层',
      );
    });
  });

  group('文件附件', () {
    testWidgets('点卡片直接打开；平台不支持时给出提示而不是弹操作弹层', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_attachment_');
      const String relative = 'assets/att/1.pdf';
      final File file = File(repository.store.absoluteAssetPath(relative));
      await tester.runAsync(() async {
        await file.parent.create(recursive: true);
        await file.writeAsBytes(<int>[0x25, 0x50, 0x44, 0x46]);
      });

      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('attachment', '[报告.pdf]($relative)'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);
      expect(find.textContaining('报告.pdf', findRichText: true), findsOneWidget);

      await tester.tap(find.text('附件 · 点击查看'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // PDF 走应用内预览：不依赖设备上有没有查看器，直接进预览页。
      expect(find.byType(AttachmentPreviewPage), findsOneWidget);
      expect(find.text('复制路径'), findsNothing);

      // 返回详情，长按卡片仍出操作弹层（含「打开」主操作）。
      // 预览页用全站统一的 AppBackButton（细线 chevron），不是 Material BackButton。
      await tester.tap(find.descendant(
        of: find.byType(AttachmentPreviewPage),
        matching: find.byTooltip('返回'),
      ));
      await _pumpFrames(tester, frames: 12);
      expect(find.text('附件 · 点击查看'), findsOneWidget);

      await tester.longPress(find.text('附件 · 点击查看'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('打开'), findsOneWidget);
      expect(find.text('复制路径'), findsOneWidget);
      expect(find.text('从正文移除'), findsOneWidget);
    });

    testWidgets('没有查看器时给「分享 / 复制路径」兜底，而不是一句干提示', (WidgetTester tester) async {
      // 测试环境没有原生查看器；用非 Android 平台让打开链路同步失败，
      // 避免真实文件 IO 卡在 fake-async 里（那条路只能真机验证）。
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_attachment_fallback_');
      const String relative = 'assets/att/1.docx';
      final File file = File(repository.store.absoluteAssetPath(relative));
      await tester.runAsync(() async {
        await file.parent.create(recursive: true);
        await file.writeAsBytes(<int>[0x50, 0x4b, 0x03, 0x04]);
      });

      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('attachment-docx', '[方案.docx]($relative)'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      // Word 没有应用内渲染器：走系统查看器，测试环境里必然失败 →
      // 应该弹兜底弹层，给出能走的路。
      await tester.tap(find.text('附件 · 点击查看'));
      await tester.pump();
      // 打开链路里有真实文件 IO，fake-async 下不推进，交给 runAsync 跑完。
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 120));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('本机没有可预览此文件的应用'), findsOneWidget);
      expect(find.text('分享到其他应用'), findsOneWidget);
      expect(find.text('复制路径'), findsOneWidget);
      // 框架的收尾检查早于 tearDown，必须在本用例体内还原调试开关。
      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('附件预览路由', () {
    test('PDF 与纯文本走应用内预览，Office 交给系统', () {
      expect(AttachmentPreviewPage.supports('/tmp/a.PDF'), isTrue);
      expect(AttachmentPreviewPage.supports('/tmp/a.pdf'), isTrue);
      expect(AttachmentPreviewPage.supports('/tmp/a.txt'), isTrue);
      expect(AttachmentPreviewPage.supports('/tmp/a.csv'), isTrue);
      expect(AttachmentPreviewPage.supports('/tmp/a.json'), isTrue);
      expect(AttachmentPreviewPage.supports('/tmp/a.log'), isTrue);
      // 没有内置渲染能力：仍走系统查看器 / 分享兜底。
      expect(AttachmentPreviewPage.supports('/tmp/a.docx'), isFalse);
      expect(AttachmentPreviewPage.supports('/tmp/a.xlsx'), isFalse);
      expect(AttachmentPreviewPage.supports('/tmp/a'), isFalse);
    });

    testWidgets('纯文本文件在应用内直接显示', (WidgetTester tester) async {
      final Directory directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('xiaoji_preview_'),
      ))!;
      final File file = File('${directory.path}/a.txt');
      await tester.runAsync(() => file.writeAsString('第一行\n第二行'));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: AttachmentPreviewPage(fileName: 'a.txt', path: file.path),
        ),
      );
      // 文件读取走真实 IO：在 runAsync 里给事件循环机会完成，再 pump 重建。
      for (int i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (find.byType(SelectionArea).evaluate().isNotEmpty) {
          break;
        }
      }

      // 预览正文用 SelectionArea + Text：SelectableText 会被全局的
      // BouncingScrollPhysics 吞掉拖动手势，长文本无法滚动。
      final Text text = tester.widget<Text>(
        find.descendant(
          of: find.byType(SelectionArea),
          matching: find.byType(Text),
        ),
      );
      expect(text.data, '第一行\n第二行');
    });
  });

  group('行内样式渲染（详情页）', () {
    // 直接检查 SuperText 的 richText span：这是编辑态真正画到屏幕上的样式，
    // 能捕获「样式表规则被静默丢弃」这类只在渲染层暴露的问题。
    // SuperText 未由 super_editor 导出，只能用运行时类型名取 Widget 再动态读。
    List<TextSpan> collectSpans(WidgetTester tester) {
      final List<TextSpan> spans = <TextSpan>[];
      void walk(InlineSpan span) {
        if (span is TextSpan) {
          spans.add(span);
          for (final InlineSpan child
              in span.children ?? const <InlineSpan>[]) {
            walk(child);
          }
        }
      }

      for (final Widget widget in tester.widgetList(find.byWidgetPredicate(
        (Widget w) => w.runtimeType.toString() == 'SuperText',
      ))) {
        final dynamic dynamicWidget = widget;
        walk(dynamicWidget.richText as InlineSpan);
      }
      return spans;
    }

    testWidgets('==高亮== 与 `行内码` 在详情页都带样式', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_inline_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('inline', '普通 ==高亮== 与 `行内码` 内容'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      final List<TextSpan> spans = collectSpans(tester);
      final TextSpan highlight = spans.firstWhere(
        (TextSpan s) => s.text == '高亮',
        orElse: () => const TextSpan(),
      );
      expect(highlight.style?.backgroundColor, isNotNull,
          reason: '高亮必须在详情页可见（背景色不能丢）');

      final TextSpan code = spans.firstWhere(
        (TextSpan s) => s.text == '行内码',
        orElse: () => const TextSpan(),
      );
      expect(code.style?.fontFamily, 'monospace', reason: '行内码必须是等宽字体');
      expect(code.style?.backgroundColor, isNotNull, reason: '行内码必须有浅底');
    });

    testWidgets('列表项里的行内样式同样生效', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_inline_list_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('inline_list', '- 项目 ==重点== 与 `码`'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      final List<TextSpan> spans = collectSpans(tester);
      final TextSpan highlight = spans.firstWhere(
        (TextSpan s) => s.text == '重点',
        orElse: () => const TextSpan(),
      );
      expect(highlight.style?.backgroundColor, isNotNull,
          reason: '列表项里的高亮同样要渲染');
      final TextSpan code = spans.firstWhere(
        (TextSpan s) => s.text == '码',
        orElse: () => const TextSpan(),
      );
      expect(code.style?.fontFamily, 'monospace');
    });

    testWidgets('H4–H6 与正文有层级差异（内核默认只到 H3）', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_h4_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('h4', '#### 四级标题\n\n正文内容'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      final List<TextSpan> spans = collectSpans(tester);
      final TextSpan heading = spans.firstWhere(
        (TextSpan s) => s.text == '四级标题',
        orElse: () => const TextSpan(),
      );
      final TextSpan body = spans.firstWhere(
        (TextSpan s) => s.text == '正文内容',
        orElse: () => const TextSpan(),
      );
      expect(heading.style?.fontWeight, AppWeight.semibold,
          reason: 'H4 必须比正文更重，否则与正文无异');
      // 正文没有显式字重（走默认 400），所以只校验它确实不是 semibold。
      expect(body.style?.fontWeight, isNot(AppWeight.semibold));
    });

    testWidgets('H1–H3 逐级递减且 H3 明显大于正文', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_heading_scale_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note(
            'heading_scale',
            '# 一级标题\n\n## 二级标题\n\n### 三级标题\n\n正文内容',
          ),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      final List<TextSpan> spans = collectSpans(tester);
      double sizeOf(String text) {
        return spans
                .firstWhere(
                  (TextSpan s) => s.text == text,
                  orElse: () => const TextSpan(),
                )
                .style
                ?.fontSize ??
            0;
      }

      final double h1 = sizeOf('一级标题');
      final double h2 = sizeOf('二级标题');
      final double h3 = sizeOf('三级标题');
      final double body = sizeOf('正文内容');
      expect(h1, greaterThan(h2));
      expect(h2, greaterThan(h3));
      expect(h3, greaterThan(body), reason: 'H3 与正文同字号是这轮反馈的根因');
      expect(h3 - body, greaterThanOrEqualTo(2),
          reason: 'H3 至少比正文大一档，暗色主题下才分得出来');
    });

    testWidgets('标题间距只由各自的段前距决定，空行就是一整行', (
      WidgetTester tester,
    ) async {
      final NoteRepository repository = await _createRepository(
        tester,
        'xiaoji_heading_gap_',
      );

      // 连续标题：间距 = 下一档标题的段前距（H2 20 / H3 16），不做折叠。
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('heading_tight', '# 一级标题\n## 二级标题\n### 三级标题'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      final Rect t1 = tester.getRect(find.text('一级标题', findRichText: true));
      final Rect t2 = tester.getRect(find.text('二级标题', findRichText: true));
      final Rect t3 = tester.getRect(find.text('三级标题', findRichText: true));
      final double tightGap = t2.top - t1.bottom;
      expect(tightGap, closeTo(20, 2));
      expect(t3.top - t2.bottom, closeTo(16, 2));

      // 换一份笔记时必须先卸载旧页面，否则状态复用不会重新解析正文。
      await tester.pumpWidget(const SizedBox.shrink());

      // 带空行（外部 md）：空行是普通段落，占一整行 + 段前距，
      // 和语雀里敲出来的空行一致；不再做「紧挨标题就压扁」的特殊处理。
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('heading_gap', '# 一级标题\n\n## 二级标题\n\n### 三级标题'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      final Rect h1 = tester.getRect(find.text('一级标题', findRichText: true));
      final Rect h2 = tester.getRect(find.text('二级标题', findRichText: true));
      final Rect h3 = tester.getRect(find.text('三级标题', findRichText: true));
      final double blankGap = h2.top - h1.bottom;
      // 一整行空行（约 25）+ 段前距，明显大于连续标题，但也不能无限大。
      expect(blankGap, greaterThan(tightGap + 20));
      expect(blankGap, lessThan(75));
      // H2/H3 字号不同，文本行盒内的留白略有差异，给一点余量。
      expect(h3.top - h2.bottom, closeTo(blankGap, 6));
    });

    testWidgets('代码块：字号/行高/等宽与列表摘要同源', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_code_style_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('code_style', '```dart\nvoid main() {}\n```'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      final Finder code =
          find.textContaining('void main()', findRichText: true);
      expect(code, findsOneWidget);
      final RenderParagraph paragraph =
          tester.renderObject<RenderParagraph>(code);
      final TextStyle style = paragraph.text.style!;
      expect(style.fontFamily, 'monospace');
      expect(
        style.fontSize,
        closeTo(AppFontSize.summary * 0.9, 0.01),
        reason: '详情 14.4 与列表摘要 base×0.9 必须一致',
      );
      expect(style.height, 1.55, reason: '行高要与列表的 1.55 一致');
      // 底色不再逐行画在文字上：整宽圆角卡片由组件外层 Container 提供，
      // 文字本身必须干净（否则卡片里会叠出一圈毛边）。
      expect(style.backgroundColor, isNull, reason: '文字本身不能逐行铺底');
      final bool hasCard = tester
          .widgetList<CustomPaint>(
            find.ancestor(of: code, matching: find.byType(CustomPaint)),
          )
          .isNotEmpty;
      expect(hasCard, isTrue, reason: '代码块必须有整宽圆角卡片背景');
    });

    testWidgets('代码块显示语言标签，可一键复制代码', (WidgetTester tester) async {      final List<MethodCall> calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (MethodCall call) async {
          calls.add(call);
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_code_copy_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('code_copy', '```dart\nvoid main() {}\n```'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      expect(find.text('Dart'), findsOneWidget, reason: '卡片左上角显示语言');
      final Finder copy = find.byIcon(Icons.content_copy_rounded);
      expect(copy, findsOneWidget, reason: '卡片右上角提供复制入口');

      await tester.tap(copy);
      await tester.pump();
      final MethodCall clipboard = calls.firstWhere(
        (MethodCall call) => call.method == 'Clipboard.setData',
        orElse: () => throw StateError('复制按钮没有写剪贴板'),
      );
      expect(
        (clipboard.arguments as Map<Object?, Object?>)['text'],
        'void main() {}',
        reason: '复制的是代码正文，不带围栏和语言标记',
      );
      // 等提示条自己收掉：SnackBar 的定时器留在测试结尾会被判成「定时器泄漏」。
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('长文滚动后顶栏下沿出现阅读进度', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final String body = List<String>.generate(
        60,
        (int i) => '第 $i 段正文内容',
      ).join('\n\n');
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_read_progress_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('read_progress', body),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      const ValueKey<String> barKey = ValueKey<String>('read-progress');
      expect(
        tester.widget<FractionallySizedBox>(find.byKey(barKey)).widthFactor,
        0,
        reason: '还没滚动时不该出现进度线',
      );

      await tester.drag(find.byType(SuperEditor), const Offset(0, -600));
      await tester.pumpAndSettle();

      final double? progress =
          tester.widget<FractionallySizedBox>(find.byKey(barKey)).widthFactor;
      expect(progress, isNotNull);
      expect(progress! > 0, isTrue, reason: '滚动后进度线要按比例长出来');
      expect(progress < 1, isTrue, reason: '只滚了一部分，不该是满格');
    });

    testWidgets('代码块底色与正文左缘正确', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_code_band_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('code_band', '```dart\nvoid main() {}\n```'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      final Finder code =
          find.textContaining('void main()', findRichText: true);
      // 文字左缘 = 页面边距 16 + 卡片内边距 12。
      expect(
        tester.getRect(code).left,
        closeTo(AppSpace.page + 12, 1),
      );
      expect(
        find
            .ancestor(of: code, matching: find.byType(CustomPaint))
            .evaluate()
            .isNotEmpty,
        isTrue,
        reason: '代码块要有整宽浅底卡片，和列表摘要一致',
      );
    });

    testWidgets('代码块与下一行的间距与正文段间距一致', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_code_gap_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('code_gap', '```dart\ncode line\n```\n代码后面的正文'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      final Rect code =
          tester.getRect(find.textContaining('code line', findRichText: true));
      final Rect next = tester.getRect(
        find.textContaining('代码后面的正文', findRichText: true),
      );
      // 卡片底部内边距 10 之外，间距就是下一段正文的段前距 12
      // （代码块本身只有段前距，没有段后距）。
      expect(
        next.top - code.bottom - CodeBlockCardStyle.paddingVertical,
        closeTo(12, 0.5),
      );
    });

    testWidgets('代码块：点击可定位光标，代理测量不抛异常', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_code_tap_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('code_tap', '```dart\nvoid main() {}\n```'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      await tester.tap(
        find.textContaining('void main()', findRichText: true),
        warnIfMissed: false,
      );
      await _pumpFrames(tester, frames: 8);
      expect(
        tester.takeException(),
        isNull,
        reason: '点击代码块不能抛异常',
      );
      // 清掉光标闪烁等 Ticker，避免测试结束时 Timer 仍挂着。
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('代码块：点击第三行能定位到第三行，不是只能到末尾', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_code_caret_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('code_caret', '```\nline1\nline2\nline3\n```'),
        ),
      );
      await _pumpFrames(tester, frames: 12);

      final Finder code = find.textContaining('line1', findRichText: true);
      final Rect rect = tester.getRect(code);
      // 代码块现在是 3 行（解析器不再补结尾空行）：0.8 高度落在第三行。
      // 坐标若因外层内边距偏移，会落到别的行甚至文件末尾，这里要求
      // 精确落在第三行区间。
      await tester.tapAt(Offset(rect.left + 30, rect.top + rect.height * 0.8));
      await _pumpFrames(tester, frames: 6);

      final SuperEditor superEditor =
          tester.widget<SuperEditor>(find.byType(SuperEditor));
      final DocumentSelection? selection =
          superEditor.editor.composer.selection;
      expect(selection, isNotNull);
      final TextNodePosition position =
          selection!.extent.nodePosition as TextNodePosition;
      expect(
        position.offset,
        inInclusiveRange(11, 20),
        reason: '点击第三行应落在第三行附近，不能跳到开头或末尾',
      );
      // 清掉光标闪烁等 Ticker，避免测试结束时 Timer 仍挂着。
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('代码块下方的空白可以落光标，能新起一行', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_code_below_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('code_below', '```\nline1\nline2\n```'),
        ),
      );
      await _pumpFrames(tester, frames: 12);

      final Finder code = find.textContaining('line1', findRichText: true);
      final Rect rect = tester.getRect(code);
      // 代码块容器底部 padding 10 + 块间距 8：再往下是末尾的普通空段落。
      await tester.tapAt(Offset(rect.center.dx, rect.bottom + 32));
      await _pumpFrames(tester, frames: 6);

      final SuperEditor superEditor =
          tester.widget<SuperEditor>(find.byType(SuperEditor));
      final DocumentSelection? selection =
          superEditor.editor.composer.selection;
      expect(selection, isNotNull);
      final DocumentNode node =
          superEditor.editor.document.getNodeById(selection!.extent.nodeId)!;
      expect(
        node.getMetadataValue(NodeMetadata.blockType) != codeAttribution,
        isTrue,
        reason: '代码块下方应是普通段落，能继续新起一行输入',
      );
      // 清掉光标闪烁等 Ticker，避免测试结束时 Timer 仍挂着。
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  test('代码块末尾空行再回车：退出代码块，末尾变成普通段落', () {
    // ``` 内是「line1 + 空行」，光标停在末尾空行上回车。
    final MutableDocument document = deserializeXiaojiMarkdown(
      '```\nline1\n\n```',
    );
    final ParagraphNode code = document.getNodeAt(0)! as ParagraphNode;
    expect(
      code.getMetadataValue(NodeMetadata.blockType),
      codeAttribution,
    );

    final MutableDocumentComposer composer = MutableDocumentComposer();
    final Editor editor = createXiaojiEditor(
      document: document,
      composer: composer,
    );
    composer.setSelectionWithReason(
      DocumentSelection.collapsed(
        position: DocumentPosition(
          nodeId: code.id,
          nodePosition: TextNodePosition(offset: code.text.length),
        ),
      ),
      SelectionReason.userInteraction,
    );

    editor.execute(<EditRequest>[
      InsertNewlineAtCaretRequest(Editor.createNodeId()),
    ]);

    final ParagraphNode remaining = document.getNodeAt(0)! as ParagraphNode;
    expect(
      remaining.getMetadataValue(NodeMetadata.blockType),
      codeAttribution,
      reason: '上方的代码内容要保留在代码块里',
    );
    expect(remaining.text.toPlainText(), 'line1');
    final ParagraphNode below = document.getNodeAt(1)! as ParagraphNode;
    expect(
      below.getMetadataValue(NodeMetadata.blockType),
      isNot(codeAttribution),
      reason: '末尾空行要变回普通段落（退出代码块）',
    );
    expect(below.text.toPlainText(), isEmpty);
  });

  testWidgets('分享长图直接复用详情文档布局（表格/代码块完整、宽 1080）', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final NoteRepository repository =
        await _createRepository(tester, 'xiaoji_share_layout_');
    await tester.pumpWidget(
      _buildEditor(
        repository,
        _note(
          'share_layout',
          '| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 2 |\n'
              '| 香蕉 | 3 |\n\n```dart\nvoid main() {}\n```',
        ),
        autoFocus: false,
      ),
    );
    await _pumpFrames(tester, frames: 12);

    // 文档布局在滚动容器里被 SliverToBoxAdapter 包着；
    // 分享渲染必须能把这层 sliver 拆掉，取到真正的内容盒子。
    final Finder slivers = find.descendant(
      of: find.byType(SuperEditor),
      matching: find.byType(SliverToBoxAdapter),
    );
    final RenderSliverToBoxAdapter layout = tester
        .renderObjectList<RenderSliverToBoxAdapter>(slivers)
        .firstWhere((RenderSliverToBoxAdapter sliver) {
      final RenderBox? child = sliver.child;
      return child != null && child.size.height > 150;
    });

    final Uint8List? bytes = await tester.runAsync(() {
      return renderDocumentShareImage(
        documentLayout: layout,
        background: const Color(0xFFFFFFFF),
      );
    });
    expect(bytes, isNotNull);

    final ui.Image? image = await tester.runAsync(() async {
      final ui.Codec codec = await ui.instantiateImageCodec(bytes!);
      final ui.FrameInfo frame = await codec.getNextFrame();
      return frame.image;
    });
    expect(image, isNotNull);
    // 360dp 内容宽 × 3 倍率 → 1080px，与详情页同宽同排版。
    expect(image!.width, 1080);
    expect(image.height, greaterThan(450));
    image.dispose();

    // 分享渲染走的是真实异步编码，可能留下编辑器/仓库的防抖计时器；
    // 收尾时把树和计时器一起清掉，避免测试框架报 pending timer。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  group('输入法组词下划线', () {
    testWidgets('组词区用主题色 1dp 细线，不再是默认黑色 2dp', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_composing_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('composing', '你好世界'),
          autoFocus: true,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      final SuperEditor superEditor =
          tester.widget<SuperEditor>(find.byType(SuperEditor));
      final DocumentNode node = superEditor.editor.document.getNodeAt(0)!;
      // 模拟语音输入/输入法候选：前两个字进入 composing region。
      superEditor.editor.composer.setComposingRegion(
        DocumentRange(
          start: DocumentPosition(
            nodeId: node.id,
            nodePosition: const TextNodePosition(offset: 0),
          ),
          end: DocumentPosition(
            nodeId: node.id,
            nodePosition: const TextNodePosition(offset: 2),
          ),
        ),
      );
      await tester.pump();

      final AppColors colors = AppColors.of(
        tester.element(find.byType(NewEditorPage)),
      );
      final List<StraightUnderlineStyle> styles = <StraightUnderlineStyle>[
        for (final TextComponent component
            in tester.widgetList<TextComponent>(find.byType(TextComponent)))
          for (final Underlines underline in component.underlines)
            if (underline.style is StraightUnderlineStyle)
              underline.style as StraightUnderlineStyle,
      ];
      expect(styles, isNotEmpty, reason: '组词下划线没有渲染出来');

      // super_editor 的默认值是 2dp 纯黑；1dp 说明插件的样式生效了。
      final StraightUnderlineStyle style = styles.firstWhere(
        (StraightUnderlineStyle item) => item.thickness == 1,
        orElse: () => styles.first,
      );
      expect(style.thickness, 1, reason: '组词下划线必须是 1dp 细线');
      expect(
        style.color,
        colors.accent.withValues(alpha: 0.55),
        reason: '组词下划线必须是主题色，黑色说明样式又被重置成默认值',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });
  });

  group('深色模式（本轮新增部分）', () {
    testWidgets('表格表头 / 外框 / 附件卡片都用深色 token，没有浅色残留',
        (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_dark_table_');
      const String relative = 'assets/att/1.pdf';
      final File file = File(repository.store.absoluteAssetPath(relative));
      await tester.runAsync(() async {
        await file.parent.create(recursive: true);
        await file.writeAsBytes(<int>[0x25, 0x50, 0x44, 0x46]);
      });

      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note(
            'dark-table',
            '开头一段。\n\n| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |\n\n'
                '[报告.pdf]($relative)',
          ),
          autoFocus: false,
          brightness: Brightness.dark,
        ),
      );
      await _pumpFrames(tester, frames: 12);
      expect(find.byType(MobileTable), findsOneWidget);

      // 外框描边换成深色 token（浅色值会在深色页面里亮出一条白边）。
      final DecoratedBox frame = tester.widget<DecoratedBox>(
        find
            .ancestor(
              of: find.byType(Table),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final BoxDecoration frameDecoration = frame.decoration as BoxDecoration;
      expect(frameDecoration.border!.top.color, AppColors.dark.dividerStrong);
      expect(
        frameDecoration.border!.top.color,
        isNot(AppColors.light.dividerStrong),
      );

      // 表头底色：深色下必须是「比页面亮一档」的 surface2。
      // pageAlt 在深色下是纯黑（设置页底色），拿来当表头会在正文里挖出一块黑条。
      // 底色画在整行（TableRow）上，单元格自己不再单独上色。
      final Table table = tester.widget<Table>(find.byType(Table));
      final BoxDecoration headerRow =
          table.children.first.decoration! as BoxDecoration;
      expect(headerRow.color, AppColors.dark.surface2);
      expect(headerRow.color, isNot(AppColors.dark.pageAlt));
      for (final TableRow row in table.children) {
        for (final Widget cell in row.children) {
          final box = (cell as TableCell).child as DecoratedBox;
          expect(
            box.decoration,
            const BoxDecoration(),
            reason: '整行同一底色时单元格不应再单独上色，否则会露白',
          );
        }
      }

      // 附件卡片：深色下用深色表面，不能沿用浅色底 + 深色字。
      final bool hasDarkCard = tester
          .widgetList<Material>(find.byType(Material))
          .any(
              (Material material) => material.color == AppColors.dark.surface2);
      expect(hasDarkCard, isTrue, reason: '附件卡片底色必须跟随深色主题');
    });

    testWidgets('表格长按菜单在深色下反色：白底黑字', (WidgetTester tester) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_dark_menu_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('dark-menu', '| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |'),
          autoFocus: false,
          brightness: Brightness.dark,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      await tester.longPress(find.textContaining('苹果', findRichText: true));
      await tester.pump(const Duration(milliseconds: 700));

      final Finder menu =
          find.byKey(const ValueKey<String>('table-selection-menu'));
      expect(menu, findsOneWidget);

      final Material capsule = tester.widget<Material>(
        find.descendant(of: menu, matching: find.byType(Material)).first,
      );
      expect(
        capsule.color,
        Colors.white,
        reason: '深色页面上的选区菜单要反色成白胶囊',
      );
      final Text label = tester.widget<Text>(
        find.descendant(of: menu, matching: find.byType(Text)).first,
      );
      expect(label.style?.color, Colors.black87);
    });
    testWidgets('PDF 预览页跟随深色主题：页面与阅读区都是深色底', (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: const AttachmentPreviewPage(
            fileName: '报告.pdf',
            path: '/tmp/不存在.pdf',
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      final Scaffold scaffold = tester.widget<Scaffold>(
        find.byType(Scaffold),
      );
      expect(
        scaffold.backgroundColor,
        AppColors.dark.page,
        reason: '预览页要跟随深色主题，不能沿用浅色页面底',
      );
      expect(
        tester.widget<AppBar>(find.byType(AppBar)).backgroundColor,
        AppColors.dark.page,
      );
      final AppBar appBar = tester.widget<AppBar>(find.byType(AppBar));
      expect(appBar.title, isNull, reason: '预览页只查看，不再显示文件名标题');
      expect(appBar.actions, isNull, reason: '右上角不放分享/外跳入口');
    });
  });

  group('更多菜单：字数与完整动作', () {
    testWidgets('菜单顶部显示字数，七项动作全部扁平呈现', (
      WidgetTester tester,
    ) async {
      final NoteRepository repository =
          await _createRepository(tester, 'xiaoji_menu_');
      await tester.pumpWidget(
        _buildEditor(
          repository,
          _note('menu-note', '# 标题\n\n正文内容'),
          autoFocus: false,
        ),
      );
      await _pumpFrames(tester, frames: 12);

      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      expect(find.text('6 字 · 2 行'), findsOneWidget);
      for (final String label in <String>[
        '置顶',
        '复制文本',
        '分享为图片',
        '分享 Markdown 文件',
        '历史版本',
        '锁定笔记',
        '删除',
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.text('分享与导出'), findsNothing);
      expect(find.text('查看 Markdown'), findsNothing);
      expect(find.text('Markdown 语法'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('详情菜单不重复「编辑标签」，「复制文本」给纯文本', (
    WidgetTester tester,
  ) async {
    final List<MethodCall> calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        calls.add(call);
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    final NoteRepository repository =
        await _createRepository(tester, 'xiaoji_copy_plain_');
    final Note note = Note(
      id: 'copy-plain',
      created: DateTime(2026, 11, 2, 10),
      updated: DateTime(2026, 11, 2, 10),
      tags: const <String>['工作'],
      body: '# 标题\n\n正文 **加粗** 和 [链接](https://example.com)',
    );
    await tester.pumpWidget(_buildEditor(repository, note, autoFocus: false));
    await _pumpFrames(tester, frames: 12);

    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    expect(
      find.text('编辑标签'),
      findsNothing,
      reason: '详情页页脚与工具条已有标签入口，菜单里不再重复',
    );

    await tester.tap(find.text('复制文本'));
    await tester.pump();
    final MethodCall clipboard = calls.firstWhere(
      (MethodCall call) => call.method == 'Clipboard.setData',
    );
    final String text =
        (clipboard.arguments as Map<Object?, Object?>)['text']! as String;
    expect(text, contains('标题'));
    expect(text, contains('正文 加粗 和 链接'));
    expect(text, isNot(contains('#')));
    expect(text, isNot(contains('**')));
    expect(text, isNot(contains('](http')));

    // 等提示条收掉，避免定时器泄漏。
    await tester.pump(const Duration(seconds: 5));
  });
}
