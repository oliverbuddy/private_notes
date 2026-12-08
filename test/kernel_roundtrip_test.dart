import 'package:flutter_test/flutter_test.dart';
import 'package:super_editor/super_editor.dart';
import 'package:xiaoji/editor/lab/image_display_size.dart';
import 'package:xiaoji/editor/lab/xiaoji_markdown.dart';

/// M1 安全底线：md 解析 → 文档 → 小记序列化器 必须幂等且不丢内容。
/// 编辑器怎么改排版都行，用户数据一个字都不能动。
void main() {
  const sample = '''# 标题一

**加粗**、*斜体*、`行内码`，还有一段中文正文。

1. 有序一
2. 有序二
   1. 嵌套子项
- 无序一项
- 无序二项

- [ ] 待办未完成
- [x] 待办已完成
> 这是一行引用

---

收尾段落。''';

  String roundTrip(String md) {
    final doc = deserializeXiaojiMarkdown(md);
    return serializeDocumentToXiaojiMarkdown(doc);
  }

  test('解析残留的占位符 / 控制字符会被清掉，不会显示成乱码', () {
    String texts(MutableDocument doc) => doc
        .whereType<TextNode>()
        .map((TextNode node) => node.text.toPlainText())
        .join('|');

    // 哨兵（空行占位）被内核并进引用 / 标题文本时，详情页会在空行上
    // 显示成一个方块——解析结束必须兜底清掉。
    final MutableDocument quote =
        deserializeXiaojiMarkdown('> 引用\uE000\n\n> 引用2');
    final MutableDocument header = deserializeXiaojiMarkdown('# 标题\uE000');
    final MutableDocument control = deserializeXiaojiMarkdown('正文\u0000');

    expect(texts(quote), isNot(contains('\uE000')));
    expect(texts(header), isNot(contains('\uE000')));
    expect(texts(control), isNot(contains('\u0000')));
    // 正常文字不能被一起删掉。
    expect(texts(quote), contains('引用'));
    expect(texts(header), contains('标题'));
    expect(texts(control), contains('正文'));
  });

  test('围栏代码块的语言标记往返保留', () {
    const String body = '```dart\nvoid main() { print(1); }\n```';
    final doc = deserializeXiaojiMarkdown(body);
    final String out = serializeDocumentToXiaojiMarkdown(doc);
    expect(out, contains('```dart'));
    expect(out, contains('void main() { print(1); }'));
  });

  test('代码内容含 ``` 时围栏自动加长，不会被提前闭合', () {
    const String body = '````\n```\n片段\n```\n````';
    final doc = deserializeXiaojiMarkdown(body);
    final String out = serializeDocumentToXiaojiMarkdown(doc);
    expect(out.split('\n').first, '````');
    expect(out, contains('片段'));
  });

  test('==高亮== 解析成属性，标记字符从正文里移除', () {
    final doc = deserializeXiaojiMarkdown('这是 ==重点== 内容');
    final node = doc.getNodeAt(0)! as ParagraphNode;
    expect(node.text.toPlainText(), '这是 重点 内容');
    expect(
      node.text.spans.getAllAttributionsAt(3).contains(highlightAttribution),
      isTrue,
    );
    expect(
      node.text.spans.getAllAttributionsAt(0).contains(highlightAttribution),
      isFalse,
    );
  });

  test('==高亮== 序列化回标记，且往返幂等', () {
    final String out = roundTrip('这是 ==重点== 内容');
    expect(out, contains('==重点=='));
    expect(roundTrip(out), out);
  });

  test('高亮与粗体叠加时两种属性都保留', () {
    final doc = deserializeXiaojiMarkdown('**==重点==**');
    final node = doc.getNodeAt(0)! as ParagraphNode;
    expect(node.text.toPlainText(), '重点');
    final Set<Attribution> attrs = node.text.spans.getAllAttributionsAt(0);
    expect(attrs.contains(highlightAttribution), isTrue);
    expect(attrs.contains(boldAttribution), isTrue);
    final String out = serializeDocumentToXiaojiMarkdown(doc);
    expect(out, contains('==重点=='));
    expect(out, contains('**'));
  });

  test('代码块里的 == 不当高亮语法', () {
    final doc = deserializeXiaojiMarkdown('```\na == b\n```');
    final String out = serializeDocumentToXiaojiMarkdown(doc);
    expect(out, contains('a == b'));
    expect(out, isNot(contains('==a')));
  });

  test('表格单元格里的 ==高亮== 同样生效', () {
    final doc = deserializeXiaojiMarkdown(
      '| 名称 | 说明 |\n| --- | --- |\n| 甲 | ==重点== |',
    );
    final table = doc.getNodeAt(0)! as TableBlockNode;
    expect(table.getCell(rowIndex: 1, columnIndex: 1).text.toPlainText(), '重点');
    expect(
      serializeDocumentToXiaojiMarkdown(doc),
      contains('| 甲 | ==重点== |'),
    );
  });

  test('嵌套待办独立成节点，缩进与勾选状态都保留', () {
    const String body = '- [ ] 父\n  - [x] 子';
    final doc = deserializeXiaojiMarkdown(body);
    final List<TaskNode> tasks = doc.whereType<TaskNode>().toList();
    expect(tasks, hasLength(2));
    expect(tasks[0].text.toPlainText(), '父');
    expect(tasks[0].indent, 0);
    expect(tasks[1].text.toPlainText(), '子');
    expect(tasks[1].indent, 1);
    expect(tasks[1].isComplete, isTrue);

    final String out = serializeDocumentToXiaojiMarkdown(doc);
    expect(out, contains('- [ ] 父'));
    expect(out, contains('  - [x] 子'));
  });

  test('待办下的无序子项不会被并进父项文本', () {
    const String body = '- [ ] 父\n  - 子项';
    final doc = deserializeXiaojiMarkdown(body);
    expect(doc.whereType<TaskNode>().length, 1);
    final ListItemNode child = doc.whereType<ListItemNode>().single;
    expect(child.text.toPlainText(), '子项');
    expect(child.indent, 1);
    expect(
      serializeDocumentToXiaojiMarkdown(doc),
      contains('  - 子项'),
    );
  });

  test('嵌套引用保留层级，不会被压平成一层', () {
    const String body = '> 外层\n> > 内层';
    final doc = deserializeXiaojiMarkdown(body);
    final List<ParagraphNode> quotes = doc
        .whereType<ParagraphNode>()
        .where(
          (ParagraphNode node) =>
              node.getMetadataValue(NodeMetadata.blockType) ==
              blockquoteAttribution,
        )
        .toList();
    expect(quotes.length, 2, reason: '每行一个引用段落');
    expect(quotes[0].text.toPlainText(), '外层');
    expect(
      quotes[0].getMetadataValue(kQuoteDepthMetadata),
      isNull,
      reason: '单层引用不写多余元数据',
    );
    expect(quotes[1].text.toPlainText(), '内层');
    expect(quotes[1].getMetadataValue(kQuoteDepthMetadata), 2);

    final String out = serializeDocumentToXiaojiMarkdown(doc);
    expect(out, contains('> 外层\n> > 内层'), reason: '层级必须写回源码');
    expect(roundTrip(out), out, reason: '往返幂等');
  });

  test('三层嵌套引用往返保留', () {
    const String body = '> > > 三层\n> > 二层\n> 一层';
    expect(roundTrip(body), body);
  });

  test('嵌套引用里的行内样式往返保留', () {
    const String body = '> **加粗** 外层\n> > `内层代码`';
    final doc = deserializeXiaojiMarkdown(body);
    final List<ParagraphNode> quotes = doc
        .whereType<ParagraphNode>()
        .where(
          (ParagraphNode node) =>
              node.getMetadataValue(NodeMetadata.blockType) ==
              blockquoteAttribution,
        )
        .toList();
    expect(quotes.length, 2);
    expect(
      quotes[0].text.spans.getAllAttributionsAt(0).contains(boldAttribution),
      isTrue,
    );
    expect(
      quotes[1].text.spans.getAllAttributionsAt(0).contains(codeAttribution),
      isTrue,
    );
    final String out = serializeDocumentToXiaojiMarkdown(doc);
    expect(out, contains('> **加粗** 外层'));
    expect(out, contains('> > `内层代码`'));
  });

  test('缩进代码块不在结尾多出空行，往返幂等', () {
    const String body = '    code line\n    second';
    final String once = roundTrip(body);
    expect(once, '```\ncode line\nsecond\n```');
    expect(roundTrip(once), once);
  });

  test('围栏代码块解析后不带解析器补的结尾换行，往返幂等', () {
    const String body = '```dart\nline1\nline2\n```';
    final ParagraphNode code =
        deserializeXiaojiMarkdown(body).getNodeAt(0)! as ParagraphNode;
    // 解析器会补一个结尾换行，详情页就会永远多显示一行空白（用户反馈）。
    expect(code.text.toPlainText(), 'line1\nline2');
    expect(roundTrip(body), body);
  });

  test('代码块末尾有意留的空行往返保留', () {
    const String body = '```\na\n\n```';
    final ParagraphNode code =
        deserializeXiaojiMarkdown(body).getNodeAt(0)! as ParagraphNode;
    // 只去掉解析器合成的那个换行：用户留的空行仍是 `a\n`。
    expect(code.text.toPlainText(), 'a\n');
    expect(roundTrip(body), body);
  });

  test('setext 标题转成 ATX，不会把 === / --- 留在正文里', () {
    final ParagraphNode h1 =
        deserializeXiaojiMarkdown('标题\n===').getNodeAt(0)! as ParagraphNode;
    expect(
      h1.getMetadataValue(NodeMetadata.blockType),
      header1Attribution,
    );
    final ParagraphNode h2 =
        deserializeXiaojiMarkdown('标题\n---').getNodeAt(0)! as ParagraphNode;
    expect(
      h2.getMetadataValue(NodeMetadata.blockType),
      header2Attribution,
    );
  });

  test('转义输入的语法字符写回时仍保持字面量', () {
    const String body = r'不是\*斜体\*';
    final doc = deserializeXiaojiMarkdown(body);
    final ParagraphNode node = doc.getNodeAt(0)! as ParagraphNode;
    expect(node.text.toPlainText(), '不是*斜体*');
    expect(
      node.text.spans.hasAttributionAt(2, attribution: italicsAttribution),
      isFalse,
    );
    expect(serializeDocumentToXiaojiMarkdown(doc), contains(r'\*斜体\*'));
  });

  test('行内码自带反引号时用更长的围栏，往返不破坏', () {
    const String body = '``a `b` c``';
    final String once = roundTrip(body);
    expect(once, '``a `b` c``');
    expect(roundTrip(once), once);
  });

  test('有序列表起始编号保留，后续编号顺延', () {
    const String body = '5. 第五\n6. 第六\n7. 第七';
    final String out = roundTrip(body);
    expect(out, '5. 第五\n6. 第六\n7. 第七');
    expect(roundTrip(out), out);
  });

  test('嵌套有序列表各自保留自己的起始编号', () {
    const String body = '3. 外层\n   1. 内层一\n   2. 内层二';
    final String out = roundTrip(body);
    expect(out, contains('3. 外层'));
    expect(out, contains('1. 内层一'));
    expect(out, contains('2. 内层二'));
  });

  test('有序项显示编号 = 起始编号 + 层内序号 - 1', () {
    final doc = deserializeXiaojiMarkdown('5. 甲\n6. 乙');
    final List<ListItemNode> items = doc.whereType<ListItemNode>().toList();
    final ({int ordinal, int start}) first =
        orderedListItemNumber(doc, items[0])!;
    final ({int ordinal, int start}) second =
        orderedListItemNumber(doc, items[1])!;
    expect(first.start + first.ordinal - 1, 5);
    expect(second.start + second.ordinal - 1, 6);
  });

  test('链接 title 并入链接属性，往返保留', () {
    const String body = '[文字](https://example.com "标题")';
    final doc = deserializeXiaojiMarkdown(body);
    final ParagraphNode node = doc.getNodeAt(0)! as ParagraphNode;
    final LinkAttribution link = node.text.spans
        .getAllAttributionsAt(0)
        .whereType<LinkAttribution>()
        .first;
    expect(link, isA<XiaojiLinkAttribution>());
    expect((link as XiaojiLinkAttribution).title, '标题');
    expect(
      serializeDocumentToXiaojiMarkdown(doc),
      contains('[文字](https://example.com "标题")'),
    );
  });

  test('单引号 / 括号形式的链接 title 也归一化成双引号', () {
    expect(
      roundTrip("[文字](https://a.com '标题')"),
      contains('[文字](https://a.com "标题")'),
    );
    expect(
      roundTrip('[文字](https://b.com (标题))'),
      contains('[文字](https://b.com "标题")'),
    );
  });

  test('没有 title 的链接保持原样', () {
    expect(
      roundTrip('[文字](https://example.com)'),
      contains('[文字](https://example.com)'),
    );
  });

  test('待办后紧跟图片：图片仍是独立 ImageNode', () {
    const String body = '- [ ] read book\n![](assets/n/1.jpg#xiaoji-small)';
    // 待办项是「可被续行的容器」：后面直接跟图片时，按 CommonMark 解析的
    // 消费方会把图片并进待办项。写回时补一个空行才是可移植的源码。
    const String canonical =
        '- [ ] read book\n\n![](assets/n/1.jpg#xiaoji-small)';
    final doc = deserializeXiaojiMarkdown(body);
    final List<String> types =
        doc.map((DocumentNode n) => n.runtimeType.toString()).toList();
    expect(
      doc.any((DocumentNode n) => n is ImageNode),
      isTrue,
      reason: '节点类型：$types',
    );
    expect(serializeDocumentToXiaojiMarkdown(doc), canonical);
    // 补的空行必须是稳定输出：再存一次不能继续变长。
    expect(
      serializeDocumentToXiaojiMarkdown(deserializeXiaojiMarkdown(canonical)),
      canonical,
    );
  });

  test('正文段落紧跟图片：图片仍是独立 ImageNode', () {
    const String body = '超长图\n![](assets/n/1.jpg#xiaoji-small)';
    final doc = deserializeXiaojiMarkdown(body);
    final List<String> types =
        doc.map((DocumentNode n) => n.runtimeType.toString()).toList();
    expect(
      doc.any((DocumentNode n) => n is ImageNode),
      isTrue,
      reason: '节点类型：$types',
    );
    expect(serializeDocumentToXiaojiMarkdown(doc), body);
  });

  test('图片小图标记往返保持，且能还原真实路径', () {
    final doc = deserializeXiaojiMarkdown('![](assets/n/1.jpg#xiaoji-small)');
    final ImageNode image =
        doc.firstWhere((DocumentNode n) => n is ImageNode) as ImageNode;

    expect(image.imageUrl, 'assets/n/1.jpg#xiaoji-small');
    expect(imageDisplaySizeOf(image.imageUrl), ImageDisplaySize.small);
    expect(imageFilePath(image.imageUrl), 'assets/n/1.jpg');

    final out = serializeDocumentToXiaojiMarkdown(doc);
    expect(out, contains('#xiaoji-small'));

    // 大图：去掉标记后是干净路径。
    expect(
      imageUrlWithSize(image.imageUrl, ImageDisplaySize.large),
      'assets/n/1.jpg',
    );
  });

  test('解析→序列化幂等：第二次往返不再改变内容', () {
    final out1 = roundTrip(sample);
    final out2 = roundTrip(out1);

    expect(out2, out1, reason: '第二次保存不应改变内容（幂等）');
  });

  test('关键内容全部保留', () {
    final out = roundTrip(sample);

    expect(out, contains('# 标题一'));
    expect(out, contains('**加粗**'));
    expect(out, contains('*斜体*'));
    expect(out, contains('中文正文'));
    expect(out, contains('1. 有序一'));
    expect(out, contains('2. 有序二'));
    expect(out, contains('1. 嵌套子项'));
    expect(out, contains('- 无序一项'));
    expect(out, contains('- [ ] 待办未完成'));
    expect(out, contains('- [x] 待办已完成'));
    expect(out, contains('> 这是一行引用'));
    expect(out, contains('---'));
    expect(out, contains('收尾段落'));
  });

  test('有序列表编号同层连续，嵌套子层从 1 重新计', () {
    final out = roundTrip('1. 甲\n2. 乙\n   1. 子\n2. 丙');
    expect(out, contains('1. 甲'));
    expect(out, contains('2. 乙'));
    expect(out, contains('1. 子'));
    expect(out, contains('3. 丙'), reason: '弹回父级后编号接续');
  });

  test('待办状态在往返中保持', () {
    final out = roundTrip('- [ ] 甲\n- [x] 乙');
    expect(out, contains('- [ ] 甲'));
    expect(out, contains('- [x] 乙'));
  });

  test('代码块内容不丢', () {
    final out = roundTrip('```void main() {}\nprint(1);\n```');
    expect(out, contains('print(1);'));
  });

  test('多行引用逐行带 "> " 前缀（按行解析不会被拆成普通段落）', () {
    final out = roundTrip('> 引用第一行\n> 引用第二行');
    expect(out, contains('> 引用第一行'));
    expect(out, contains('> 引用第二行'));
    expect(
      out.split('\n').every(
          (String line) => !line.contains('引用') || line.startsWith('> ')),
      isTrue,
      reason: '引用行必须都带前缀，否则列表摘要会把后续行当普通段落',
    );
  });

  test('任务行后紧跟的段落被拆回独立块（黏连修复）', () {
    final doc = deserializeXiaojiMarkdown('- [ ] 待办\n紧跟段落');
    expect(doc.whereType<TaskNode>().length, 1, reason: '任务只有首行');
    final task = doc.whereType<TaskNode>().first;
    expect(task.text.toPlainText(), '待办');
    expect(
      serializeDocumentToXiaojiMarkdown(doc),
      contains('紧跟段落'),
      reason: '段落内容保留',
    );
  });

  test('空行哨兵绝不写进存储（列表/图片/引用后空行）', () {
    const List<String> samples = <String>[
      '> a\n> b\n\n文字',
      '- 一\n\n正文',
      '- [ ] 甲\n\n- [x] 乙',
      '![](assets/n/1.jpg)\n\n文字',
      '正文\n\n下一段',
      '# 标题\n\n正文',
    ];
    for (final sample in samples) {
      final String out = roundTrip(sample);
      expect(
        out.contains('\uE000'),
        isFalse,
        reason: '样本「$sample」把解析期哨兵写进了存储（摘要会显示成 ☒ 乱码）',
      );
    }
    // 列表旁边的空行不按「空段落」处理：它属于列表的松散结构，按行解析
    // 会把层级带歪；但文字不能丢、也绝不能把哨兵写进存储。
    final String listOut = roundTrip('- 一\n\n正文');
    expect(listOut, contains('一'));
    expect(listOut, contains('正文'));
  });

  test('附件行独占一段，往返不丢（卡片才能被识别）', () {
    const md = '正文\n[报告.pdf](assets/n1/a.pdf)\n![](assets/n1/1.jpg)';
    final doc = deserializeXiaojiMarkdown(md);
    // 末尾始终补一个空段落（编辑期底部可落的空白），不算正文段落。
    final paragraphs = doc
        .whereType<ParagraphNode>()
        .where((ParagraphNode node) => node.text.isNotEmpty)
        .toList();
    expect(paragraphs.length, 2, reason: '正文与附件行必须拆成两个段落');
    final attachment = paragraphs.last;
    expect(attachment.text.toPlainText(), '报告.pdf');
    final link = attachment.text.spans
        .getAllAttributionsAt(0)
        .whereType<LinkAttribution>()
        .single;
    expect(link.plainTextUri, 'assets/n1/a.pdf');

    final out = serializeDocumentToXiaojiMarkdown(doc);
    expect(out, contains('正文'));
    expect(out, contains('[报告.pdf](assets/n1/a.pdf)'));
    expect(out, contains('![](assets/n1/1.jpg)'));
  });

  test('表格：解析成表节点，序列化保持行列与表头', () {
    const String body = '| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |';
    final doc = deserializeXiaojiMarkdown(body);
    expect(
      doc.any((DocumentNode node) => node is TableBlockNode),
      isTrue,
      reason: '节点类型：${doc.map((DocumentNode n) => n.runtimeType).toList()}',
    );
    expect(serializeDocumentToXiaojiMarkdown(doc), body);
  });

  test('表格：紧跟在段落后面（无空行）仍能识别，写回时补空行', () {
    const String body = '前文\n| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |';
    // 管道表格不能打断段落：紧跟正文时表头会被并进上一段。解析端保持
    // 宽容（用户粘贴进来的紧凑源码也能识别），写回端补一个空行保证
    // 导出到别的 Markdown 工具时表格还在。
    const String canonical =
        '前文\n\n| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |';
    final doc = deserializeXiaojiMarkdown(body);
    expect(
      doc.any((DocumentNode node) => node is TableBlockNode),
      isTrue,
      reason: '节点类型：${doc.map((DocumentNode n) => n.runtimeType).toList()}',
    );
    expect(serializeDocumentToXiaojiMarkdown(doc), canonical);
    expect(
      serializeDocumentToXiaojiMarkdown(deserializeXiaojiMarkdown(canonical)),
      canonical,
      reason: '补的空行必须稳定，不能每次保存都多一行',
    );
  });

  test('表格：单元格内的行内样式往返不丢', () {
    const String body = '| 名称 | 说明 |\n| --- | --- |\n| 苹果 | **甜** |';
    final doc = deserializeXiaojiMarkdown(body);
    expect(serializeDocumentToXiaojiMarkdown(doc), body);
  });

  test('表格后的段落不会被吞进表格（空行哨兵不能紧贴表格）', () {
    // 回归：空行被替换成哨兵（非空文本行）后，管道表格会把它和后续正文
    // 一起当成表格行，存盘后原文丢失。
    const String body = '| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |\n\n'
        '表格后面的正文';
    final doc = deserializeXiaojiMarkdown(body);

    final TableBlockNode table = doc.whereType<TableBlockNode>().single;
    expect(table.rowCount, 2, reason: '表头 + 1 行数据，不能再吞正文');
    expect(
      doc.whereType<ParagraphNode>().any(
            (ParagraphNode n) => n.text.toPlainText() == '表格后面的正文',
          ),
      isTrue,
      reason: '表格后的正文必须是独立段落',
    );

    final String back = serializeDocumentToXiaojiMarkdown(doc);
    expect(back, contains('表格后面的正文'));
    expect(back, contains('| 苹果 | 3 |'));

    // 再解析一次，结构稳定。
    final MutableDocument again = deserializeXiaojiMarkdown(back);
    expect(again.whereType<TableBlockNode>().single.rowCount, 2);
  });

  group('裸链接自动识别', () {
    LinkAttribution? linkAt(MutableDocument doc, int offset) {
      final ParagraphNode paragraph =
          doc.whereType<ParagraphNode>().first;
      return paragraph.text.spans
          .getAllAttributionsAt(offset)
          .whereType<LinkAttribution>()
          .firstOrNull;
    }

    test('正文里的 https 地址变成链接，保存时原样写回', () {
      const String body = '参考 https://example.com/a?b=1 这段';
      final MutableDocument doc = deserializeXiaojiMarkdown(body);
      final LinkAttribution? link = linkAt(doc, '参考 '.length);
      expect(link, isNotNull, reason: '裸地址应该识别成链接');
      expect(link!.plainTextUri, 'https://example.com/a?b=1');

      final String out = serializeDocumentToXiaojiMarkdown(doc);
      expect(out, body, reason: '不能偷偷改写成 [url](url)');
      expect(roundTrip(out), out, reason: '往返必须幂等');
    });

    test('中文标点不会被吞进链接', () {
      const String body = '见 https://example.com/x。后面还有字';
      final MutableDocument doc = deserializeXiaojiMarkdown(body);
      final LinkAttribution? link = linkAt(doc, '见 '.length);
      expect(link?.plainTextUri, 'https://example.com/x');
      expect(serializeDocumentToXiaojiMarkdown(doc), body);
    });

    test('括号成对时属于地址，不成对时收尾', () {
      final MutableDocument paired = deserializeXiaojiMarkdown(
        'https://example.com/a_(b)',
      );
      expect(
        linkAt(paired, 0)?.plainTextUri,
        'https://example.com/a_(b)',
      );

      final MutableDocument wrapped =
          deserializeXiaojiMarkdown('(https://example.com/a)');
      expect(linkAt(wrapped, 1)?.plainTextUri, 'https://example.com/a');
    });

    test('代码块与行内码里的地址保持原样', () {
      final MutableDocument block = deserializeXiaojiMarkdown(
        '```\nhttps://example.com\n```',
      );
      expect(
        block
            .whereType<ParagraphNode>()
            .first
            .text
            .spans
            .getAllAttributionsAt(0)
            .whereType<LinkAttribution>(),
        isEmpty,
      );

      final MutableDocument inline =
          deserializeXiaojiMarkdown('`https://example.com` 是行内码');
      expect(linkAt(inline, 0), isNull);
    });

    test('已有的 Markdown 链接不受影响，也不会嵌套', () {
      const String body = '[点这里](https://example.com) 和 https://b.com';
      final MutableDocument doc = deserializeXiaojiMarkdown(body);
      final String out = serializeDocumentToXiaojiMarkdown(doc);
      expect(out, contains('[点这里](https://example.com)'));
      expect(out, contains('https://b.com'));
      expect(roundTrip(out), out);
    });
  });

  group('块边界：相邻块之间该补的空行', () {
    test('列表项后面的正文不会被并进列表项', () {
      // 回归：用户在列表项下面按回车退出列表再写正文，文档里是两个相邻
      // 节点（列表项 + 段落）。若写回时不留空行，`- 项\n正文` 会被任何
      // CommonMark 解析器当成列表项的续行——笔记重开后正文变成列表里的
      // 第二条，列表结构也被改写。
      final MutableDocument doc = MutableDocument(nodes: <DocumentNode>[
        ListItemNode(
          id: 'li',
          itemType: ListItemType.unordered,
          text: AttributedText('列表项'),
        ),
        ParagraphNode(id: 'p', text: AttributedText('这是正文')),
      ]);

      final String out = serializeDocumentToXiaojiMarkdown(doc);
      expect(out, '- 列表项\n\n这是正文');

      final MutableDocument again = deserializeXiaojiMarkdown(out);
      expect(again.whereType<ListItemNode>().length, 1);
      final List<String> texts = again
          .whereType<ParagraphNode>()
          .map((ParagraphNode n) => n.text.toPlainText())
          .where((String t) => t.isNotEmpty)
          .toList();
      expect(texts, contains('这是正文'), reason: '正文必须仍是独立段落');
      expect(
        serializeDocumentToXiaojiMarkdown(again),
        out,
        reason: '补出来的空行必须是稳定输出',
      );
    });

    test('正文后面的分隔线不会被读成二级标题', () {
      // 回归：`正文\n---` 是 setext 二级标题语法，用户画的分隔线会消失、
      // 正文变成大标题。
      const String body = '这是正文\n\n---';
      final MutableDocument doc = deserializeXiaojiMarkdown(body);
      final String out = serializeDocumentToXiaojiMarkdown(doc);
      expect(out, contains('\n---'), reason: '分隔线必须写回');

      final MutableDocument again = deserializeXiaojiMarkdown(out);
      expect(again.whereType<HorizontalRuleNode>().length, 1);
      final ParagraphNode text =
          again.whereType<ParagraphNode>().firstWhere(
                (ParagraphNode n) => n.text.toPlainText() == '这是正文',
              );
      expect(
        text.getMetadataValue(NodeMetadata.blockType),
        paragraphAttribution,
        reason: '正文不能被 setext 规则改成标题',
      );
    });

    test('同一段列表内部不插空行', () {
      const String body = '- 一\n- 二\n- 三';
      expect(roundTrip(body), body);
    });

    test('非 1 起始的有序列表紧跟正文时也要空行', () {
      // CommonMark 只允许「1.」开头的有序列表打断段落：`正文\n3. 第三步`
      // 在别的解析器里会变成正文的一行，编号和列表结构一起丢。
      final MutableDocument doc = MutableDocument(nodes: <DocumentNode>[
        ParagraphNode(id: 'p', text: AttributedText('准备工作：')),
        ListItemNode(
          id: 'o1',
          itemType: ListItemType.ordered,
          text: AttributedText('第三步'),
          metadata: const <String, dynamic>{kOrderedStartMetadata: 3},
        ),
        ListItemNode(
          id: 'o2',
          itemType: ListItemType.ordered,
          text: AttributedText('第四步'),
        ),
      ]);

      final String out = serializeDocumentToXiaojiMarkdown(doc);
      expect(out, '准备工作：\n\n3. 第三步\n4. 第四步');

      // 回读后仍然是「正文 + 两行有序列表」，编号从 3 开始。
      final MutableDocument again = deserializeXiaojiMarkdown(out);
      final List<ListItemNode> items =
          again.whereType<ListItemNode>().toList();
      expect(items.length, 2);
      expect(items.first.text.toPlainText(), '第三步');
      expect(serializeDocumentToXiaojiMarkdown(again), out);
    });

    test('引用后面的正文不会被并进引用', () {
      const String body = '> 引用一行\n正文';
      final MutableDocument doc = deserializeXiaojiMarkdown(body);
      final String out = serializeDocumentToXiaojiMarkdown(doc);
      expect(out, '> 引用一行\n\n正文');
      expect(roundTrip(out), out);
    });
  });

  group('行内样式与链接的组合', () {
    test('加粗里含链接：强调标记不能被链接截断', () {
      // 回归：旧实现遇到链接会先关掉外层 `**`，写出
      // `**前面 **[链接](u) **后面**` —— 两个 `**` 都被空格挡住、不能闭合，
      // 渲染出来是字面量星号。
      const String body = '**前面 [链接](https://a.com) 后面**';
      expect(roundTrip(body), body);
    });

    test('链接文字里的行内码写在方括号内部', () {
      // 写成 `` `[code](url)` `` 会把整段变成行内码，链接语法原样显示。
      const String body = '[`code`](https://a.com)';
      expect(roundTrip(body), body);
    });

    test('链接文字加粗：粗体只作用在链接文字上', () {
      const String body = '[**粗体链接**](https://a.com)';
      final String out = roundTrip(body);
      expect(out, '**[粗体链接](https://a.com)**');

      final MutableDocument again = deserializeXiaojiMarkdown(out);
      final TextNode line = again.whereType<TextNode>().first;
      final LinkAttribution? link = line.text.spans
          .getAllAttributionsAt(0)
          .whereType<LinkAttribution>()
          .firstOrNull;
      expect(link?.plainTextUri, 'https://a.com');
      expect(
        line.text.spans.getAllAttributionsAt(0).contains(boldAttribution),
        isTrue,
        reason: '链接文字必须还是粗体',
      );
    });

    test('加粗 / 删除线里含行内码：围栏不能被内外标记打断', () {
      for (final String body in <String>[
        '**前 `code` 后**',
        '~~前 `code` 后~~',
        '*前 `code` 后*',
      ]) {
        expect(roundTrip(body), body, reason: body);
      }
    });

    test('加粗里的链接带 title 时也能原样往返', () {
      const String body = '**见 [文档](https://a.com "标题") 哦**';
      expect(roundTrip(body), body);
    });
  });
}
