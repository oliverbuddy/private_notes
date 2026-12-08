import 'package:flutter/foundation.dart' show debugPrint;
import 'package:super_editor/super_editor.dart';

/// 任务行：`- [ ]` / `- [x]`（含 `*`/`+` 与缩进）。
final RegExp _taskLinePattern = RegExp(r'^\s*[-*+]\s\[[ xX]\]\s');

/// 普通列表行（含任务行）。
final RegExp _listLinePattern = RegExp(r'^\s*([-*+]\s|\d+[.)]\s)');

/// 管道表格行（GFM）：表格没有「空行结束」语法，相邻空行不能被哨兵替换。
final RegExp _tableLinePattern = RegExp(r'^\s*\|');

/// 解析前规范化。
///
/// super_editor 的 markdown 解析器有一个实测缺陷：任务行若与前面的列表
/// 用空行隔开（松散列表），checkbox 的勾选状态会丢失、文本带前导换行。
/// 这里把「普通列表行 ↔ 任务行」之间的空行删掉（只在解析副本上做，
/// 不改原文件）——其余空行原样保留，普通列表之间的分段不受影响。
String normalizeMarkdownForKernel(String md) {
  final lines = md.split('\n');
  final out = <String>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.trim().isEmpty && out.isNotEmpty && i < lines.length - 1) {
      final prev = out.last;
      var next = '';
      for (var j = i + 1; j < lines.length; j++) {
        if (lines[j].trim().isNotEmpty) {
          next = lines[j];
          break;
        }
      }
      final crossesTask = (_listLinePattern.hasMatch(prev) &&
              _taskLinePattern.hasMatch(next)) ||
          (_taskLinePattern.hasMatch(prev) && _listLinePattern.hasMatch(next));
      if (crossesTask) {
        continue;
      }
    }
    out.add(line);
  }
  return out.join('\n');
}

/// `==高亮==` 的行内属性。
///
/// super_editor 内核只认粗体/斜体/删除线/行内码/链接，高亮是扩展语法：
/// 解析后我们把标记字符摘掉、把区间打上这个自定义属性，
/// 渲染端（编辑器 inlineTextStyler / 首页摘要）再按属性上色。
const Attribution highlightAttribution = NamedAttribution('highlight');

/// `==高亮==`：等号对之间不能有等号或换行（与主流实现一致）。
final RegExp _highlightPattern = RegExp(r'==([^=\n]+)==');

/// 把 `==...==` 换成 [highlightAttribution]，标记字符从文本里删除。
///
/// 返回 null 表示这段文本没有高亮标记。已有的行内样式（粗体/链接等）
/// 会按「删除标记后的新位置」重映射，不会因为位置变化而错位。
AttributedText? _highlightToAttribution(AttributedText source) {
  final String plain = source.toPlainText();
  if (!plain.contains('==')) {
    return null;
  }
  final List<RegExpMatch> matches =
      _highlightPattern.allMatches(plain).toList();
  if (matches.isEmpty) {
    return null;
  }

  final StringBuffer buffer = StringBuffer();
  final List<({int start, int end})> highlightRanges =
      <({int start, int end})>[];
  // 被删掉的 `==` 标记（每个标记 2 个字符），用于把旧下标映射到新文本。
  final List<({int oldStart, int oldEnd})> removed =
      <({int oldStart, int oldEnd})>[];
  var oldCursor = 0;
  var newLength = 0;
  for (final RegExpMatch match in matches) {
    final String before = plain.substring(oldCursor, match.start);
    buffer.write(before);
    newLength += before.length;

    final String inner = match.group(1)!;
    final int start = newLength;
    buffer.write(inner);
    newLength += inner.length;
    highlightRanges.add((start: start, end: newLength - 1));

    removed.add((oldStart: match.start, oldEnd: match.start + 1));
    removed.add((oldStart: match.end - 2, oldEnd: match.end - 1));
    oldCursor = match.end;
  }
  buffer.write(plain.substring(oldCursor));

  final AttributedText result = AttributedText(buffer.toString());

  int mapIndex(int oldIndex) {
    var shift = 0;
    for (final ({int oldStart, int oldEnd}) range in removed) {
      if (oldIndex > range.oldEnd) {
        shift += range.oldEnd - range.oldStart + 1;
        continue;
      }
      if (oldIndex >= range.oldStart) {
        // 落在被删掉的标记里（如 `==重点==` 整体是粗体时，粗体区间从
        // 第一个 `=` 开始）：夹到标记后的第一个字符，样式不丢。
        return range.oldStart - shift;
      }
      // removed 按位置升序，后面的都比 oldIndex 大。
      break;
    }
    return oldIndex - shift;
  }

  if (plain.isNotEmpty) {
    final spans = source.spans.getAttributionSpansInRange(
      attributionFilter: (Attribution _) => true,
      start: 0,
      end: plain.length - 1,
    );
    for (final span in spans) {
      final int start = mapIndex(span.start);
      final int end = mapIndex(span.end);
      if (start < 0 || end < start || start >= result.length) {
        continue;
      }
      result.addAttribution(
        span.attribution,
        SpanRange(start, end >= result.length ? result.length - 1 : end),
      );
    }
  }
  for (final ({int start, int end}) range in highlightRanges) {
    if (range.end < range.start || range.start >= result.length) {
      continue;
    }
    result.addAttribution(
      highlightAttribution,
      SpanRange(range.start, range.end),
    );
  }
  return result;
}

/// 裸链接：正文里直接写 `https://…` 也要能点。
///
/// 只认带协议头的完整地址 —— `www.example.com` / `example.com` 无法可靠
/// 判断是不是网址（可能是文件名、包名），宁可不识别。字符集刻意不含
/// 空白、尖括号与引号，中文标点天然成为边界。
final RegExp _bareUrlPattern = RegExp(
  r'https?://[A-Za-z0-9\-._~:/?#\[\]@!$&()*+,;=%]+',
);

/// 把正文里的裸链接变成链接属性（代码块与行内码保持原样）。
///
/// 与 Typora / 语雀 一致：粘贴一个网址进来就能直接点开，不用手动补
/// `[]()`。序列化时文字与地址相同的链接会按裸地址写回（见
/// [_inlineMarkdown]），所以往返不改变用户源码。
void _applyAutoLinks(MutableDocument document) {
  for (var i = 0; i < document.nodeCount; i++) {
    final DocumentNode? node = document.getNodeAt(i);
    // TableBlockNode 不是 TextNode：表格单元格是只读内容，点不了链接，
    // 这里不染色（染了反而像「能点但没反应」）。
    if (node is! TextNode) {
      continue;
    }
    if (node.getMetadataValue(NodeMetadata.blockType) == codeAttribution) {
      continue;
    }
    final AttributedText? linked = _autoLinkText(node.text);
    if (linked == null) {
      continue;
    }
    document.replaceNodeById(node.id, node.copyTextNodeWith(text: linked));
  }
}

/// 给一段文本里的裸链接加 [LinkAttribution]；没有可加的返回 null。
AttributedText? _autoLinkText(AttributedText source) {
  final String plain = source.toPlainText();
  if (!plain.contains('://')) {
    return null;
  }
  final List<({int start, int end})> ranges = <({int start, int end})>[];
  for (final RegExpMatch match in _bareUrlPattern.allMatches(plain)) {
    final int start = match.start;
    final int end = _trimUrlEnd(plain, start, match.end);
    if (end <= start) {
      continue;
    }
    // 行内码里的地址是示例代码，不是可点链接。
    if (source.spans.hasAttributionAt(start, attribution: codeAttribution)) {
      continue;
    }
    // 已经是链接（`[文字](地址)`）：不要重复叠加，否则序列化会嵌套。
    if (source.spans
        .getAllAttributionsAt(start)
        .whereType<LinkAttribution>()
        .isNotEmpty) {
      continue;
    }
    ranges.add((start: start, end: end - 1));
  }
  if (ranges.isEmpty) {
    return null;
  }

  final AttributedText result = AttributedText(plain);
  if (plain.isNotEmpty) {
    final spans = source.spans.getAttributionSpansInRange(
      attributionFilter: (Attribution _) => true,
      start: 0,
      end: plain.length - 1,
    );
    for (final span in spans) {
      result.addAttribution(span.attribution, SpanRange(span.start, span.end));
    }
  }
  for (final ({int start, int end}) range in ranges) {
    result.addAttribution(
      LinkAttribution(plain.substring(range.start, range.end + 1)),
      SpanRange(range.start, range.end),
    );
  }
  return result;
}

/// URL 结尾的标点不算地址的一部分：`见 https://a.com。`、`(https://a.com)`
/// 这两种写法都很常见。
int _trimUrlEnd(String text, int start, int end) {
  var e = end;
  while (e > start) {
    final String ch = text[e - 1];
    if (ch == ')') {
      // 括号成对说明它属于地址本身（如维基百科词条），不成对才去掉。
      final String candidate = text.substring(start, e);
      final int opens = '('.allMatches(candidate).length;
      final int closes = ')'.allMatches(candidate).length;
      if (opens >= closes) {
        break;
      }
      e--;
      continue;
    }
    if ('.,;:!?\'"'.contains(ch)) {
      e--;
      continue;
    }
    break;
  }
  return e;
}

/// 对所有文本节点应用 `==高亮==`（代码块内部保持原样）。
void _applyHighlights(MutableDocument document) {
  for (var i = 0; i < document.nodeCount; i++) {
    final DocumentNode? node = document.getNodeAt(i);
    if (node == null) {
      continue;
    }
    if (node is TableBlockNode) {
      // 表格单元格也要支持：重建整张表的单元格网格。
      List<List<TextNode>>? cells;
      for (var r = 0; r < node.rowCount; r++) {
        for (var c = 0; c < node.columnCount; c++) {
          final TextNode cell = node.getCell(rowIndex: r, columnIndex: c);
          final AttributedText? text = _highlightToAttribution(cell.text);
          if (text == null) {
            continue;
          }
          cells ??= <List<TextNode>>[
            for (var row = 0; row < node.rowCount; row++)
              List<TextNode>.from(node.getRow(row)),
          ];
          cells[r][c] = cell.copyTextNodeWith(text: text);
        }
      }
      if (cells != null) {
        document.replaceNodeById(
          node.id,
          TableBlockNode(
            id: node.id,
            cells: cells,
            metadata: node.copyMetadata(),
          ),
        );
      }
      continue;
    }
    if (node is! TextNode) {
      continue;
    }
    // 代码块里的 == 是代码，不是语法。
    if (node.getMetadataValue(NodeMetadata.blockType) == codeAttribution) {
      continue;
    }
    final AttributedText? text = _highlightToAttribution(node.text);
    if (text != null) {
      document.replaceNodeById(node.id, node.copyTextNodeWith(text: text));
    }
  }
}

/// 嵌套引用的层级（`> > 文本` = 2）。存在节点 metadata 里，序列化时再写回。
///
/// super_editor 的引用块没有层级字段，内核解析器还会把多层引用拼成一段
/// 文字；不额外记住层级的话，`> > 内层` 保存后就变成 `> 内层`，用户的
/// 结构被悄悄改掉。
const String kQuoteDepthMetadata = 'quoteDepth';

/// 解析前的块级语法修补。
///
/// 内核解析器有几处与 CommonMark 的偏差，必须在解析前校正：
///  - **setext 标题**（`标题` 下一行 `===` / `---`）不会被识别，`===` / `---`
///    会变成正文或分隔线 → 转成 ATX（`# ` / `## `）；
///  - **嵌套引用**（`> > 文本`）会把两层文本直接拼在一起（「外层内层」）
///    → 解析前先记下层级、文本按单层喂给内核，解析后再把层级写回节点；
///  - **缩进的列表/待办**会被并进上一项文本（子任务标记直接丢失）
///    → 解析时先去掉缩进，解析后再把层级写回节点。
({String markdown, List<int> listIndents, List<int> quoteDepths})
    _normalizeBlockSpecials(String md) {
  final List<String> lines = md.split('\n');
  final List<String> out = <String>[];
  final List<int> indents = <int>[];
  final List<int> quoteDepths = <int>[];
  var insideFence = false;
  for (final String line in lines) {
    final String trimmedLeft = line.trimLeft();
    if (trimmedLeft.startsWith('```') || trimmedLeft.startsWith('~~~')) {
      insideFence = !insideFence;
      out.add(line);
      continue;
    }
    if (insideFence) {
      out.add(line);
      continue;
    }

    // setext 标题：只能跟在普通段落行后面。
    final RegExpMatch? setext = RegExp(r'^\s{0,3}(=+|-+)\s*$').firstMatch(line);
    if (setext != null && out.isNotEmpty && _isPlainParagraphLine(out.last)) {
      final bool h1 = setext.group(1)!.startsWith('=');
      out[out.length - 1] = '${h1 ? '#' : '##'} ${out.last.trim()}';
      continue;
    }

    // 引用（含嵌套）：记下层级，文本压成单层交给内核。
    final RegExpMatch? quote =
        RegExp(r'^(\s*)((?:>[ \t]*)+)(.*)$').firstMatch(line);
    if (quote != null) {
      final int depth = '>'.allMatches(quote.group(2)!).length;
      quoteDepths.add(depth);
      // 单层引用原样保留：改写会把 `>   两端对齐的出处` 这类有意留白的
      // 内容吃掉，只有嵌套才需要压平给内核。
      out.add(depth == 1 ? line : '${quote.group(1)}> ${quote.group(3)!.trimLeft()}');
      continue;
    }

    // 列表/待办：记录层级，解析时按顶层处理。
    final RegExpMatch? list =
        RegExp(r'^(\s*)((?:[-*+]|\d+[.)])\s+.*)$').firstMatch(line);
    if (list != null) {
      final int width = _indentWidth(list.group(1)!);
      indents.add(width ~/ 2);
      out.add(width > 0 ? list.group(2)! : line);
      continue;
    }
    out.add(line);
  }
  return (
    markdown: out.join('\n'),
    listIndents: indents,
    quoteDepths: quoteDepths,
  );
}

/// 这一行是不是「可以被 setext 下划线升级」的普通段落行。
bool _isPlainParagraphLine(String line) {
  final String t = line.trimLeft();
  if (t.isEmpty || t == _blankParagraphSentinel) {
    return false;
  }
  if (t.startsWith('#') ||
      t.startsWith('>') ||
      t.startsWith('|') ||
      t.startsWith('```') ||
      t.startsWith('~~~')) {
    return false;
  }
  return !RegExp(r'^([-*+]|\d+[.)])\s').hasMatch(t);
}

/// 缩进宽度：空格 1，Tab 按 4 计。
int _indentWidth(String indent) {
  var width = 0;
  for (final int unit in indent.codeUnits) {
    width += unit == 9 ? 4 : 1;
  }
  return width;
}

/// 把解析前记录的列表层级写回节点。
///
/// 节点数量对不上（解析器吞掉了某行）时整体放弃，避免把层级错位到
/// 别的条目上 —— 宁可层级不准，也不能把内容挂到错误的父项。
void _restoreListIndents(MutableDocument document, List<int> indents) {
  if (indents.isEmpty) {
    return;
  }
  final List<DocumentNode> items = <DocumentNode>[
    for (var i = 0; i < document.nodeCount; i++)
      if (document.getNodeAt(i) case final DocumentNode node
          when node is ListItemNode || node is TaskNode)
        node,
  ];
  if (items.length != indents.length) {
    debugPrint(
      '[markdown] 列表层级记录数不一致：nodes=${items.length} '
      'lines=${indents.length}，跳过层级还原',
    );
    return;
  }
  for (var i = 0; i < items.length; i++) {
    final DocumentNode node = items[i];
    final int depth = indents[i];
    if (node is TaskNode) {
      if (node.indent != depth) {
        document.replaceNodeById(node.id, node.copyTaskWith(indent: depth));
      }
    } else if (node is ListItemNode) {
      if (node.indent != depth) {
        document.replaceNodeById(node.id, node.copyListItemWith(indent: depth));
      }
    }
  }
}

/// 链接 title（`[文字](url "标题")`）的承载者。
///
/// 内核的 [LinkAttribution] 只有 URI，没有 title；这里用子类挂上 title，
/// 序列化时再写回。子类仍然是一个 LinkAttribution，打开链接、点击判定、
/// 复制粘贴都不受影响。
class XiaojiLinkAttribution extends LinkAttribution {
  const XiaojiLinkAttribution(super.plainTextUri, [super.uri, this.title = '']);

  /// `[文字](url "标题")` 里的标题，空串表示没有标题。
  final String title;
}

/// 链接 title 的提取结果。
///
/// 解析前先把 title 从 `[文字](url "标题")` 里摘出来（内核不认），
/// 解析后按 URL 顺序回填到对应的 [LinkAttribution] 上。
final RegExp _linkWithTitlePattern = RegExp(
  r'''!?\[([^\]\n]*)\]\(\s*([^)\s]+)\s+(?:"([^"]*)"|'([^']*)'|\(([^)]*)\))\s*\)''',
);

({String markdown, Map<String, List<String>> titles}) _extractLinkTitles(
  String md,
) {
  final Map<String, List<String>> titles = <String, List<String>>{};
  final String stripped = md.replaceAllMapped(_linkWithTitlePattern, (Match m) {
    final String url = m.group(2)!;
    final String title = m.group(3) ?? m.group(4) ?? m.group(5) ?? '';
    titles.putIfAbsent(url, () => <String>[]).add(title);
    return '${m.group(0)!.startsWith('!') ? '!' : ''}[${m.group(1)}]($url)';
  });
  return (markdown: stripped, titles: titles);
}

/// 把 title 回填到链接属性上（普通段落与表格单元格都处理）。
void _restoreLinkTitles(
  MutableDocument document,
  Map<String, List<String>> titles,
) {
  if (titles.isEmpty) {
    return;
  }
  for (var i = 0; i < document.nodeCount; i++) {
    final DocumentNode? node = document.getNodeAt(i);
    if (node == null) {
      continue;
    }
    if (node is TableBlockNode) {
      List<List<TextNode>>? cells;
      for (var r = 0; r < node.rowCount; r++) {
        for (var c = 0; c < node.columnCount; c++) {
          final TextNode cell = node.getCell(rowIndex: r, columnIndex: c);
          final AttributedText? text = _linkTitleText(cell.text, titles);
          if (text == null) {
            continue;
          }
          cells ??= <List<TextNode>>[
            for (var row = 0; row < node.rowCount; row++)
              List<TextNode>.from(node.getRow(row)),
          ];
          cells[r][c] = cell.copyTextNodeWith(text: text);
        }
      }
      if (cells != null) {
        document.replaceNodeById(
          node.id,
          TableBlockNode(
            id: node.id,
            cells: cells,
            metadata: node.copyMetadata(),
          ),
        );
      }
      continue;
    }
    if (node is! TextNode) {
      continue;
    }
    final AttributedText? text = _linkTitleText(node.text, titles);
    if (text != null) {
      document.replaceNodeById(node.id, node.copyTextNodeWith(text: text));
    }
  }
}

/// 把一段文本里的链接换成带 title 的子类；没有可回填的 title 时返回 null。
AttributedText? _linkTitleText(
  AttributedText source,
  Map<String, List<String>> titles,
) {
  AttributedText? result;
  var i = 0;
  while (i < source.length) {
    final LinkAttribution? link = source.spans
        .getAllAttributionsAt(i)
        .whereType<LinkAttribution>()
        .firstOrNull;
    if (link == null) {
      i++;
      continue;
    }
    final SpanRange range = source.spans.getAttributedRange({link}, i);
    final List<String>? queue = titles[link.plainTextUri];
    final String title =
        queue != null && queue.isNotEmpty ? queue.removeAt(0) : '';
    if (title.isNotEmpty) {
      result ??= source.copyText(0);
      result.removeAttribution(link, range);
      result.addAttribution(
        XiaojiLinkAttribution(link.plainTextUri, link.uri, title),
        range,
      );
    }
    i = range.end + 1;
  }
  return result;
}

/// 有序列表起始编号的 metadata key。
///
/// 内核模型里有序项只有「同层第几个」，没有起始编号（`5.` 会被写成 `1.`）。
/// 解析前按行记录源编号，解析后把每个 run 的起始编号挂到节点上；
/// 渲染与序列化都按「起始编号 + 层内序号 - 1」计算。
const String kOrderedStartMetadata = 'orderedStart';

/// 解析前依序收集有序列表行的编号（含缩进行，跳过代码块）。
List<int> _collectOrderedNumbers(String markdown) {
  final List<int> numbers = <int>[];
  var insideFence = false;
  for (final String line in markdown.split('\n')) {
    final String t = line.trimLeft();
    if (t.startsWith('```') || t.startsWith('~~~')) {
      insideFence = !insideFence;
      continue;
    }
    if (insideFence) {
      continue;
    }
    final RegExpMatch? m = RegExp(r'^(\d+)[.)]\s+').firstMatch(t);
    if (m != null) {
      numbers.add(int.parse(m.group(1)!));
    }
  }
  return numbers;
}

/// 有序项的「层内序号」与「run 起始编号」。
///
/// 序号规则与内核一致：向上找同层连续的有序项；遇到同层无序项或非列表块
/// 就断开。起始编号取该 run 第一项上记录的 metadata。
({int ordinal, int start})? orderedListItemNumber(
  Document document,
  ListItemNode item,
) {
  if (item.type != ListItemType.ordered) {
    return null;
  }
  var ordinal = 1;
  ListItemNode first = item;
  DocumentNode? above = document.getNodeBeforeById(item.id);
  while (above is ListItemNode && above.indent >= item.indent) {
    if (above.indent == item.indent) {
      if (above.type != ListItemType.ordered) {
        break;
      }
      ordinal++;
      first = above;
    }
    above = document.getNodeBeforeById(above.id);
  }
  final int start =
      (first.getMetadataValue(kOrderedStartMetadata) as int?) ?? 1;
  return (ordinal: ordinal, start: start);
}

/// 把源编号按 run 写回节点（0 基 run 的首项保存起始编号）。
void _restoreOrderedStarts(MutableDocument document, List<int> numbers) {
  if (numbers.isEmpty) {
    return;
  }
  final List<ListItemNode> items = <ListItemNode>[
    for (var i = 0; i < document.nodeCount; i++)
      if (document.getNodeAt(i) case final ListItemNode node
          when node.type == ListItemType.ordered)
        node,
  ];
  if (items.length != numbers.length) {
    debugPrint(
      '[markdown] 有序列表编号记录数不一致：nodes=${items.length} '
      'lines=${numbers.length}，跳过起始编号还原',
    );
    return;
  }
  final Map<String, int> sourceById = <String, int>{
    for (var i = 0; i < items.length; i++) items[i].id: numbers[i],
  };
  for (final ListItemNode item in items) {
    // 找这个 run 的第一项（与 orderedListItemNumber 同规则）。
    ListItemNode first = item;
    DocumentNode? above = document.getNodeBeforeById(item.id);
    while (above is ListItemNode && above.indent >= item.indent) {
      if (above.indent == item.indent) {
        if (above.type != ListItemType.ordered) {
          break;
        }
        first = above;
      }
      above = document.getNodeBeforeById(above.id);
    }
    final int start = sourceById[first.id] ?? 1;
    if (start > 1) {
      document.replaceNodeById(
        item.id,
        item.copyListItemWith(metadata: <String, dynamic>{
          ...item.metadata,
          kOrderedStartMetadata: start,
        }),
      );
    }
  }
}

/// 代码块语言标记的 metadata key。
///
/// super_editor 的模型只存代码文本，不记住围栏后面的语言（` ```dart `
/// 解析后只剩代码内容）。这里在解析后把语言按顺序挂到节点 metadata 上，
/// 序列化时再写回，保证「复制一段带语言的代码 → 保存 → 重开」不丢信息。
const String kCodeLanguageMetadata = 'codeLanguage';

/// 依序收集围栏代码块的语言标记（与文档里代码块的出现顺序一致）。
///
/// 同时支持 ``` 与 ~~~ 两种围栏；只有「同字符、长度不小于开启围栏、
/// 后面没有内容」的行才算闭合，避免把代码里的 ``` 当成结束。
List<String> _collectCodeFenceLanguages(String markdown) {
  final List<String> languages = <String>[];
  String fenceChar = '';
  int fenceLength = 0;
  for (final String line in markdown.split('\n')) {
    final RegExpMatch? match =
        RegExp(r'^([`~]{3,})([^`~]*)$').firstMatch(line.trimLeft());
    if (match == null) {
      continue;
    }
    final String marker = match.group(1)!;
    final String info = match.group(2)!.trim();
    if (fenceLength == 0) {
      fenceChar = marker[0];
      fenceLength = marker.length;
      languages.add(info);
    } else if (marker[0] == fenceChar &&
        marker.length >= fenceLength &&
        info.isEmpty) {
      fenceChar = '';
      fenceLength = 0;
    }
  }
  return languages;
}

/// 去掉解析器给代码块补的结尾换行。
///
/// 内核会把 ```\na\nb\n``` 解析成 `a\nb\n`（结尾多一个换行），渲染时
/// 代码块永远多出一行空白（用户反馈「详情代码块最后老是自动加一行」）。
/// 这里在解析后统一去掉**这一个**合成换行：用户自己在代码块末尾留的
/// 空行仍然保留（`a\n\n` → `a\n`，渲染成 a + 一行空行）。
///
/// 与 [serializeDocumentToXiaojiMarkdown] 配套：那边不再负责删换行，
/// 否则用户有意留的末尾空行会在保存时被吃掉。
void _stripCodeFenceTrailingNewline(MutableDocument document) {
  for (var i = 0; i < document.nodeCount; i++) {
    final DocumentNode? node = document.getNodeAt(i);
    if (node is! ParagraphNode ||
        node.getMetadataValue(NodeMetadata.blockType) != codeAttribution) {
      continue;
    }
    final String plain = node.text.toPlainText();
    if (!plain.endsWith('\n')) {
      continue;
    }
    document.replaceNodeById(
      node.id,
      node.copyTextNodeWith(text: node.text.copyText(0, plain.length - 1)),
    );
  }
}

/// 把语言标记按顺序写回代码块节点。
void _restoreCodeFenceLanguages(
  MutableDocument document,
  List<String> languages,
) {
  if (languages.isEmpty) {
    return;
  }
  var index = 0;
  for (var i = 0; i < document.nodeCount; i++) {
    final DocumentNode? node = document.getNodeAt(i);
    if (node == null ||
        node is! ParagraphNode ||
        node.getMetadataValue(NodeMetadata.blockType) != codeAttribution) {
      continue;
    }
    if (index >= languages.length) {
      return;
    }
    final String language = languages[index++];
    if (language.isEmpty) {
      continue;
    }
    document.replaceNodeById(
      node.id,
      node.copyWithAddedMetadata(<String, dynamic>{
        kCodeLanguageMetadata: language,
      }),
    );
  }
}

/// 解析入口：规范化 + super_editor 解析 + 空行/任务行/附件行拆分。
/// 编辑页与测试统一走这里。
MutableDocument deserializeXiaojiMarkdown(String md) {
  final String prepared = _isolateImageLines(_protectBlankLines(md));
  // 块级修补（setext 标题 / 嵌套引用 / 列表缩进）要在解析前完成。
  final ({String markdown, List<int> listIndents, List<int> quoteDepths})
      specials = _normalizeBlockSpecials(prepared);
  // 链接 title 内核不认：先摘出来，解析后再回填到链接属性上。
  final ({String markdown, Map<String, List<String>> titles}) links =
      _extractLinkTitles(specials.markdown);
  // 语言标记 / 有序编号要先按源码顺序收集：解析后的文档里没有这些信息。
  final List<String> codeLanguages = _collectCodeFenceLanguages(links.markdown);
  final List<int> orderedNumbers = _collectOrderedNumbers(links.markdown);
  final document = deserializeMarkdownToDocument(
    normalizeMarkdownForKernel(links.markdown),
  );
  _restoreListIndents(document, specials.listIndents);
  _restoreOrderedStarts(document, orderedNumbers);
  _stripCodeFenceTrailingNewline(document);
  _restoreCodeFenceLanguages(document, codeLanguages);
  _applyHighlights(document);
  _restoreLinkTitles(document, links.titles);
  // 裸链接识别放在所有文本改写之后：位置以最终文本为准。
  _applyAutoLinks(document);
  _restoreTableCellBreaks(document);
  // 内核解析器不认分隔行的对齐（表头固定写成 center、`:---` 也被丢掉），
  // 必须按源码把对齐回填到每一格，否则「标题栏设了左对齐，重开变居中」。
  _restoreTableAlign(document, links.markdown);
  _splitMultilineTasks(document);
  _splitAttachmentLines(document);
  _splitSentinelParagraphs(document);
  _stripStrayMarkers(document);
  _ensureTrailingParagraph(document);
  // 撤销/重做会先把文档 reset 回「构造时的节点快照」，再逐条重放历史命令。
  // 上面的后处理都是在构造之后 insert 的，不在那份快照里：撤销时节点 id
  // 对不上，重放会整体失效，选区还会被留在已删除的节点上 —— 内核 Android
  // 手势层每帧校正光标可见性时会抛空指针，页面就白屏（用户反馈「撤销无效
  // 且白屏」）。用最终的节点列表重新构造一次，让快照与打开时看到的内容一致。
  // 同时把「相邻行」还原成独立段落（见 [_splitLineBreaks]）。
  final List<DocumentNode> finalized = <DocumentNode>[];
  var quoteCursor = 0;
  for (final DocumentNode node in document) {
    if (node is ParagraphNode) {
      if (node.getMetadataValue(NodeMetadata.blockType) ==
          blockquoteAttribution) {
        final ({List<DocumentNode> nodes, int used}) split =
            _splitQuoteLines(node, specials.quoteDepths, quoteCursor);
        quoteCursor += split.used;
        finalized.addAll(split.nodes);
        continue;
      }
      finalized.addAll(_splitLineBreaks(node));
    } else {
      finalized.add(node);
    }
  }
  return MutableDocument(nodes: finalized);
}

/// 把一条引用段落按行拆开，并把「第几层」写回每一行的元数据。
///
/// 内核会把 `> a\n> > b` 并成一个带换行的引用段落，合并时层级已经丢了；
/// 这里按源码顺序把 [_normalizeBlockSpecials] 记下的层级逐行分配回去。
/// 空行不占层级记录（内核可能把整行丢掉），记录不够时退回单层。
({List<DocumentNode> nodes, int used}) _splitQuoteLines(
  ParagraphNode node,
  List<int> depths,
  int cursor,
) {
  final String plain = node.text.toPlainText();
  final List<String> lines = plain.split('\n');
  final List<DocumentNode> nodes = <DocumentNode>[];
  var used = 0;
  var offset = 0;
  for (var i = 0; i < lines.length; i++) {
    final String line = lines[i];
    final bool empty = line.trim().isEmpty;
    final int depth =
        empty || cursor + used >= depths.length ? 1 : depths[cursor + used];
    if (!empty) {
      used++;
    }
    final Map<String, dynamic> metadata =
        Map<String, dynamic>.from(node.metadata)..remove(kQuoteDepthMetadata);
    if (depth > 1) {
      metadata[kQuoteDepthMetadata] = depth;
    }
    nodes.add(
      ParagraphNode(
        id: i == 0 ? node.id : Editor.createNodeId(),
        text: line.isEmpty
            ? AttributedText()
            : node.text.copyText(offset, offset + line.length),
        indent: node.indent,
        metadata: metadata,
      ),
    );
    offset += line.length + 1;
  }
  return (nodes: nodes, used: used);
}

/// 普通段落里的换行按「换一段」拆开。
///
/// 保存格式是一段一行（见 [serializeDocumentToXiaojiMarkdown]），相邻两段在
/// 文件里就是相邻两行；内核的 markdown 解析器会把相邻行并成一个带软换行的
/// 段落。结果同一篇笔记：编辑时每行是独立段落（段间距 12），重开变成一整段
/// （段间距全丢）。用户把标题退格降级成正文后，那一行是独立段落，间距就比
/// 周围「被并掉的正文」大（用户反馈）。这里按行拆回独立段落，与保存格式和
/// 编辑态保持一致。
///
/// 只处理顶层普通段落：引用/标题/列表/待办/代码块/表格单元格各自有语义，
/// 不参与拆分。
List<DocumentNode> _splitLineBreaks(ParagraphNode node) {
  final Object? blockType = node.getMetadataValue(NodeMetadata.blockType);
  if (blockType != null && blockType != paragraphAttribution) {
    return <DocumentNode>[node];
  }
  final String plain = node.text.toPlainText();
  if (!plain.contains('\n')) {
    return <DocumentNode>[node];
  }
  final List<String> lines = plain.split('\n');
  // 末尾的空行只是文件结尾的换行，不是用户敲出来的空段落：丢掉，
  // 避免每次打开笔记末尾都多出一条空行。
  while (lines.length > 1 && lines.last.isEmpty) {
    lines.removeLast();
  }
  final List<DocumentNode> parts = <DocumentNode>[];
  var offset = 0;
  for (var i = 0; i < lines.length; i++) {
    final String line = lines[i];
    parts.add(
      ParagraphNode(
        id: i == 0 ? node.id : Editor.createNodeId(),
        text: line.isEmpty
            ? AttributedText()
            : node.text.copyText(offset, offset + line.length),
        indent: node.indent,
        metadata: Map<String, dynamic>.from(node.metadata),
      ),
    );
    offset += line.length + 1;
  }
  return parts;
}

/// 把表格单元格里的 `<br>` 还原成换行。
///
/// 序列化时单元格内的换行写成 `<br>`（GFM 事实标准）；重新打开时如果不
/// 还原，单元格里会残留一段字面量 `<br>`，看起来像「多行被压成一行还多了
/// 个标签」。单元格里的行内样式很少见，这里按纯文本重建，样式不保留。
void _restoreTableCellBreaks(MutableDocument document) {
  final RegExp brPattern = RegExp(r'<br\s*/?>', caseSensitive: false);
  // 先收集再替换：遍历过程中改文档会打断迭代器。
  final List<TableBlockNode> tables = <TableBlockNode>[];
  for (final DocumentNode node in document) {
    if (node is TableBlockNode) {
      tables.add(node);
    }
  }
  for (final TableBlockNode table in tables) {
    final List<List<TextNode>> rows = <List<TextNode>>[];
    bool changed = false;
    for (int r = 0; r < table.rowCount; r++) {
      final List<TextNode> row = <TextNode>[];
      for (int c = 0; c < table.columnCount; c++) {
        final TextNode cell = table.getCell(rowIndex: r, columnIndex: c);
        final String plain = cell.text.toPlainText();
        if (!brPattern.hasMatch(plain)) {
          row.add(cell);
          continue;
        }
        changed = true;
        row.add(
          TextNode(
            id: cell.id,
            text: AttributedText(plain.replaceAll(brPattern, '\n')),
            metadata: Map<String, dynamic>.from(cell.metadata),
          ),
        );
      }
      rows.add(row);
    }
    if (!changed) {
      continue;
    }
    document.replaceNodeById(
      table.id,
      TableBlockNode(
        id: table.id,
        cells: rows,
        metadata: Map<String, dynamic>.from(table.metadata),
      ),
    );
  }
}

/// 按源码的分隔行把列对齐回填到表格的所有单元格（含表头）。
///
/// super_editor 的 GFM 解析器对表格对齐的处理不可靠：实测 `| :--- | :---: |`
/// 解析后表头两格都是 `center`、数据首列是 null，表头完全拿不到分隔行的
/// 对齐。这里直接读源码分隔行，统一写回每一格；`---`（默认）会清掉
/// textAlign，序列化时仍写回 `---`，不会改动用户的 md。
void _restoreTableAlign(MutableDocument document, String markdown) {
  final List<List<String?>> aligns = _tableAlignsInMarkdown(markdown);
  if (aligns.isEmpty) {
    return;
  }
  final List<TableBlockNode> tables = <TableBlockNode>[];
  for (final DocumentNode node in document) {
    if (node is TableBlockNode) {
      tables.add(node);
    }
  }
  if (tables.length != aligns.length) {
    return;
  }
  for (var i = 0; i < tables.length; i++) {
    final TableBlockNode table = tables[i];
    final List<String?> columns = aligns[i];
    if (columns.length != table.columnCount) {
      continue;
    }
    final List<List<TextNode>> rows = <List<TextNode>>[];
    bool changed = false;
    for (var r = 0; r < table.rowCount; r++) {
      final List<TextNode> row = <TextNode>[];
      for (var c = 0; c < table.columnCount; c++) {
        final TextNode cell = table.getCell(rowIndex: r, columnIndex: c);
        final Object? current = cell.metadata[TextNodeMetadata.textAlign];
        final String? target = columns[c];
        if (current == target || (target == null && current == null)) {
          row.add(cell);
          continue;
        }
        changed = true;
        final Map<String, dynamic> metadata =
            Map<String, dynamic>.from(cell.metadata);
        if (target == null) {
          metadata.remove(TextNodeMetadata.textAlign);
        } else {
          metadata[TextNodeMetadata.textAlign] = target;
        }
        row.add(TextNode(id: cell.id, text: cell.text, metadata: metadata));
      }
      rows.add(row);
    }
    if (!changed) {
      continue;
    }
    document.replaceNodeById(
      table.id,
      TableBlockNode(
        id: table.id,
        cells: rows,
        metadata: Map<String, dynamic>.from(table.metadata),
      ),
    );
  }
}

/// 从源码里提取每张表格的逐列对齐（与表格出现顺序一致）。
List<List<String?>> _tableAlignsInMarkdown(String markdown) {
  final List<String> lines = markdown.split('\n');
  final List<List<String?>> tables = <List<String?>>[];
  for (var i = 0; i + 1 < lines.length; i++) {
    if (!lines[i].contains('|') || !_isAlignSeparatorLine(lines[i + 1])) {
      continue;
    }
    tables.add(<String?>[
      for (final String cell in _splitPipeCells(lines[i + 1]))
        switch (cell.trim()) {
          final String t when t.startsWith(':') && t.endsWith(':') => 'center',
          final String t when t.endsWith(':') => 'right',
          final String t when t.startsWith(':') => 'left',
          _ => null,
        },
    ]);
    var end = i + 2;
    while (end < lines.length && lines[end].contains('|')) {
      end++;
    }
    i = end - 1;
  }
  return tables;
}

bool _isAlignSeparatorLine(String line) {
  final String trimmed = line.trim();
  return trimmed.contains('|') &&
      trimmed.contains('-') &&
      RegExp(r'^[|\s:-]+$').hasMatch(trimmed);
}

List<String> _splitPipeCells(String line) {
  var body = line.trim();
  if (body.startsWith('|')) {
    body = body.substring(1);
  }
  if (body.endsWith('|')) {
    body = body.substring(0, body.length - 1);
  }
  final List<String> cells = <String>[];
  final StringBuffer buffer = StringBuffer();
  for (var i = 0; i < body.length; i++) {
    final String ch = body[i];
    if (ch == r'\' && i + 1 < body.length && body[i + 1] == '|') {
      buffer.write('|');
      i++;
      continue;
    }
    if (ch == '|') {
      cells.add(buffer.toString());
      buffer.clear();
      continue;
    }
    buffer.write(ch);
  }
  cells.add(buffer.toString());
  return cells;
}

/// 图片行与相邻行紧挨着时，补一个真正的空行隔开。
///
/// super_editor 的 markdown 解析器会把图片行并进**上一行**：
/// `- [ ] read book` 紧跟 `![](assets/n/1.jpg)` 时图片被当成任务续行，
/// 普通段落紧跟图片时图片也会消失（实测：重开笔记看不到图）。
/// 图片两侧只要有非空行就补空行；这些空行在 [_protectBlankLines] 之后
/// 插入，不会被转成哨兵，因此不会给文档多出空段落；序列化也不会写回
/// 这些临时空行（往返测试已覆盖）。
String _isolateImageLines(String md) {
  if (!md.contains('![')) {
    return md;
  }
  final RegExp imageLine = RegExp(r'^!\[[^\]]*\]\([^)\s]+\)[ \t\r]*$');
  final lines = md.split('\n');

  final out = <String>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (!imageLine.hasMatch(line)) {
      out.add(line);
      continue;
    }
    if (out.isNotEmpty && out.last.trim().isNotEmpty) {
      out.add('');
    }
    out.add(line);
    if (i + 1 < lines.length && lines[i + 1].trim().isNotEmpty) {
      out.add('');
    }
  }
  return out.join('\n');
}

/// 空行哨兵。
///
/// markdown 的「空行」本身只是分段符，解析器不会产出空段落节点，于是
/// 「附件和图片之间手动留的空白行」一存一读就丢了（用户反馈）。这里在
/// 解析前把**内容之间的空行**替换成一个私有区字符占位行，解析后再把
/// 含占位符的段落拆回「空段落」，从而实现空行的往返保真。
///
/// 只用私有区字符、不进存储：序列化时空段落写回成真正的空行。
const String _blankParagraphSentinel = '\uE000';

/// 把内容之间的空行替换成哨兵行（代码块内部不动）。
String _protectBlankLines(String md) {
  if (!md.contains('\n\n')) {
    return md;
  }
  final lines = md.split('\n');
  var insideFence = false;
  final out = <String>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.trimLeft().startsWith('```')) {
      insideFence = !insideFence;
      out.add(line);
      continue;
    }
    final isBlank = line.trim().isEmpty;
    // 首尾空行不产生空段落（存储里末尾留一个空行很常见）。
    final hasContentBefore = out.any((String l) => l.trim().isNotEmpty);
    final hasContentAfter =
        lines.skip(i + 1).any((String l) => l.trim().isNotEmpty);
    // 列表/待办行旁边的空行不替换成哨兵：那属于列表的松散结构，
    // 占位符会被解析器并进列表项文本（保存后写回私有区字符，列表摘要
    // 显示成「☒」乱码），也可能把缩进结构带歪。
    final prevLine = out.isEmpty ? '' : out.last;
    var nextLine = '';
    for (var j = i + 1; j < lines.length; j++) {
      if (lines[j].trim().isNotEmpty) {
        nextLine = lines[j];
        break;
      }
    }
    final touchesList = _listLinePattern.hasMatch(prevLine) ||
        _listLinePattern.hasMatch(nextLine);
    // 表格同理，而且后果更严重：管道表格没有「空行结束」的语法，解析器
    // 会一直把后续行当表格行。哨兵行是**非空文本行**，夹在表格和正文之间
    // 会把哨兵、正文一起吞进表格（实测：表格后的链接变成表格最后一行，
    // 存盘后原文丢失）。表格前后的空行必须保留成真正的空行。
    final touchesTable = _tableLinePattern.hasMatch(prevLine) ||
        _tableLinePattern.hasMatch(nextLine);
    if (!insideFence &&
        isBlank &&
        hasContentBefore &&
        hasContentAfter &&
        !touchesList &&
        !touchesTable) {
      out.add(_blankParagraphSentinel);
      continue;
    }
    out.add(line);
  }
  return out.join('\n');
}

/// 把含哨兵的段落拆成「文本段 + 空段落」的序列。
///
/// 只处理普通段落：引用/标题/代码块/列表/待办里的哨兵一律不动 ——
/// 那些节点的文本带缩进和标记语义，拆开反而会把层级带歪。
/// （列表旁边的空行已改为不替换哨兵，见 [_protectBlankLines]。）
void _splitSentinelParagraphs(MutableDocument document) {
  for (var i = 0; i < document.nodeCount; i++) {
    final node = document.getNodeAt(i);
    if (node is! ParagraphNode) {
      continue;
    }
    if (node.getMetadataValue(NodeMetadata.blockType) != null &&
        node.getMetadataValue(NodeMetadata.blockType) != paragraphAttribution) {
      continue;
    }
    final String plain = node.text.toPlainText();
    if (!plain.contains(_blankParagraphSentinel)) {
      continue;
    }

    final List<AttributedText> parts = <AttributedText>[];
    var offset = 0;
    var segmentStart = 0;
    for (final String line in plain.split('\n')) {
      if (line.trim() == _blankParagraphSentinel) {
        if (offset > segmentStart) {
          parts.add(_textSegment(node.text, segmentStart, offset - 1));
        }
        parts.add(AttributedText());
        segmentStart = offset + line.length + 1;
      }
      offset += line.length + 1;
    }
    if (segmentStart < plain.length) {
      parts.add(_textSegment(node.text, segmentStart, plain.length));
    }
    if (parts.isEmpty) {
      continue;
    }

    final int index = document.getNodeIndexById(node.id);
    final List<DocumentNode> nodes = <DocumentNode>[
      for (final AttributedText part in parts)
        ParagraphNode(id: Editor.createNodeId(), text: part),
    ];
    document.replaceNodeById(node.id, nodes.first);
    for (var k = 1; k < nodes.length; k++) {
      document.insertNodeAt(index + k, nodes[k]);
    }
    i = index + nodes.length - 1;
  }
}

/// 兜底清理解析期残留的不可见标记。
///
/// 哨兵 (`\uE000`) 只用于把空行撑到解析结束，正常情况由
/// [_splitSentinelParagraphs] 还原成空段落；但引用 / 标题 / 列表这类
/// 非普通段落会被内核把哨兵行并进同一条文本，详情页就会在空行上显示成
/// 一个方块乱码（用户反馈「空行出现奇怪符号」）。这里按字符移除，
/// 行内样式随区间一起收缩，不会再漏到画面上；`\u0000` 同理（HTML 粘贴
/// 占位符异常时可能残留）。
void _stripStrayMarkers(MutableDocument document) {
  const List<String> markers = <String>[_blankParagraphSentinel, '\u0000'];
  for (final DocumentNode node in document.toList()) {
    if (node is! TextNode) {
      continue;
    }
    AttributedText text = node.text;
    for (final String marker in markers) {
      var index = text.toPlainText().indexOf(marker);
      while (index >= 0) {
        text = text.removeRegion(startOffset: index, endOffset: index + 1);
        index = text.toPlainText().indexOf(marker);
      }
    }
    if (identical(text, node.text)) {
      continue;
    }
    document.replaceNodeById(node.id, node.copyTextNodeWith(text: text));
  }
}

/// 末尾始终补一个空段落。
///
/// 参考语雀：正文最底部永远留一行可点/可落光标的空白，否则最后一块是
/// 图片时（图片组件吃掉点击），既点不出光标也没法回车删除（用户反馈）。
/// 序列化时空段落不写盘，所以不会污染存储。
void _ensureTrailingParagraph(MutableDocument document) {
  if (document.nodeCount == 0) {
    document.insertNodeAt(
      0,
      ParagraphNode(id: Editor.createNodeId(), text: AttributedText()),
    );
    return;
  }
  final DocumentNode last = document.getNodeAt(document.nodeCount - 1)!;
  if (last is TextNode && last.text.isEmpty && last is ParagraphNode) {
    return;
  }
  document.insertNodeAt(
    document.nodeCount,
    ParagraphNode(id: Editor.createNodeId(), text: AttributedText()),
  );
}

/// 把「同一段落里夹着附件链接」的行拆成独立段落。
///
/// super_editor 的 markdown 解析器会把相邻的普通行并进同一个
/// ParagraphNode（文本里带 `\n`）。附件卡片要求整行只有一个链接，
/// 否则只能退回「蓝色下划线链接」的显示（用户反馈「附件显示有问题」）。
/// 这里按行切开，保留每段的行内样式与链接属性；序列化端逐行写回，
/// 落盘内容不变。
void _splitAttachmentLines(MutableDocument document) {
  for (var i = 0; i < document.nodeCount; i++) {
    final node = document.getNodeAt(i);
    if (node is! ParagraphNode) {
      continue;
    }
    // 只处理普通段落；引用/标题/代码块里的「附件行」不做拆分。
    final blockType = node.getMetadataValue(NodeMetadata.blockType);
    if (blockType != null && blockType != paragraphAttribution) {
      continue;
    }
    final plain = node.text.toPlainText();
    if (!plain.contains('\n')) {
      continue;
    }

    final lines = plain.split('\n');
    final links = <int, LinkAttribution>{};
    var offset = 0;
    for (var j = 0; j < lines.length; j++) {
      final lineStart = offset;
      final lineEnd = offset + lines[j].length;
      final link = _attachmentLinkInLine(node.text, lineStart, lineEnd);
      if (link != null) {
        links[j] = link;
      }
      offset = lineEnd + 1;
    }
    if (links.isEmpty) {
      continue;
    }

    final List<ParagraphNode> segments = <ParagraphNode>[];
    var segmentStart = 0;
    offset = 0;
    for (var j = 0; j < lines.length; j++) {
      final lineStart = offset;
      final lineEnd = offset + lines[j].length;
      final link = links[j];
      if (link != null) {
        var beforeEnd = lineStart;
        if (beforeEnd > segmentStart && plain[beforeEnd - 1] == '\n') {
          beforeEnd--;
        }
        if (beforeEnd > segmentStart) {
          segments.add(
            _textSegmentNode(_textSegment(node.text, segmentStart, beforeEnd)),
          );
        }
        final raw = plain.substring(lineStart, lineEnd);
        final trimmed = raw.trim();
        if (trimmed.isNotEmpty) {
          final trimStart = lineStart + raw.indexOf(trimmed);
          segments.add(_textSegmentNode(_textSegment(
            node.text,
            trimStart,
            trimStart + trimmed.length,
          )));
        }
        segmentStart = lineEnd + 1;
      }
      offset = lineEnd + 1;
    }
    if (segmentStart < plain.length) {
      segments.add(
        _textSegmentNode(_textSegment(node.text, segmentStart, plain.length)),
      );
    }
    if (segments.length <= 1) {
      continue;
    }

    final index = document.getNodeIndexById(node.id);
    document.replaceNodeById(node.id, segments.first);
    for (var k = 1; k < segments.length; k++) {
      document.insertNodeAt(index + k, segments[k]);
    }
  }
}

/// 一行（含首尾空白）里是否有覆盖整行的附件链接。
LinkAttribution? _attachmentLinkInLine(
  AttributedText text,
  int lineStart,
  int lineEnd,
) {
  final raw = text.toPlainText().substring(lineStart, lineEnd);
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  final start = lineStart + raw.indexOf(trimmed);
  final end = start + trimmed.length;
  for (final link
      in text.spans.getAllAttributionsAt(start).whereType<LinkAttribution>()) {
    if (!link.plainTextUri.startsWith('assets/')) {
      continue;
    }
    final range = text.spans.getAttributedRange({link}, start);
    if (range.start <= start && range.end >= end - 1) {
      return link;
    }
  }
  return null;
}

/// 从 [source] 切出 `[start, end)` 段落，保留区间内的行内属性。
AttributedText _textSegment(AttributedText source, int start, int end) {
  final plain = source.toPlainText();
  final AttributedText result = AttributedText(plain.substring(start, end));
  if (end <= start) {
    return result;
  }
  final spans = source.spans.getAttributionSpansInRange(
    attributionFilter: (Attribution _) => true,
    start: start,
    end: end - 1,
  );
  for (final span in spans) {
    final localStart = span.start - start;
    final localEnd = span.end - start;
    if (localStart < 0 ||
        localEnd < localStart ||
        localStart >= result.length) {
      continue;
    }
    result.addAttribution(
      span.attribution,
      SpanRange(
        localStart,
        localEnd >= result.length ? result.length - 1 : localEnd,
      ),
    );
  }
  return result;
}

ParagraphNode _textSegmentNode(AttributedText text) {
  return ParagraphNode(
    id: Editor.createNodeId(),
    text: text,
  );
}

/// 把「文本中带换行的 TaskNode」拆成 任务节点 + 后续段落节点。
///
/// markdown 解析器会把任务行后紧跟的非缩进段落并进任务文本
/// （lazy continuation），显示上段落会缩进挂在勾选框下面，很怪。
/// 按行拆开：首行留在任务里，其余每行一个段落，顺序插回任务之后。
/// 序列化端本来就把任务文本逐行写回，所以拆分不改变落盘内容。
void _splitMultilineTasks(MutableDocument document) {
  for (var i = 0; i < document.nodeCount; i++) {
    final node = document.getNodeAt(i);
    if (node is! TaskNode) {
      continue;
    }
    final plain = node.text.toPlainText();
    if (!plain.contains('\n')) {
      continue;
    }
    final lines = plain.split('\n');
    // 首行回填任务节点。
    document.replaceNodeById(
      node.id,
      TaskNode(
        id: node.id,
        text: AttributedText(lines.first.trim()),
        isComplete: node.isComplete,
        indent: node.indent,
      ),
    );
    var insertIndex = i + 1;
    for (final line in lines.skip(1)) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      document.insertNodeAt(
        insertIndex,
        ParagraphNode(
          id: Editor.createNodeId(),
          text: AttributedText(trimmed),
        ),
      );
      insertIndex++;
    }
  }
}

/// 小记方言的 Document → Markdown 序列化器。
///
/// 为什么不用 super_editor 自带的 `serializeDocumentToMarkdown`：
/// 实测（0.3.0-dev.52）它不保真 —— 有序列表每项都写 `1.`、Task 文本
/// 与标记断行、`*` 替换 `-`、列表项之间插空行。用户数据不能被编辑器
/// 悄悄改写，这里按小记的存储规范自己输出：
///  - 块与块之间不加空行（与旧版 md 文件的紧凑行式存储一致）；
///  - 列表嵌套缩进 = 两个空格 × 层级；有序编号 = 同层连续计数（模型里
///    没有原始编号，输出即规范化编号）；
///  - 无序列表一律 `-`；待办 `- [ ]` / `- [x]`；引用 `> `；
///    代码块 ``` 围栏；图片 `![alt](url)`；分隔线 `---`；
///  - 行内样式（粗体/斜体/删除线/行内码/链接）从 AttributedText 的
///    spans 重建回 md 记号。
///
/// 已知取舍：行内样式的组合顺序以「粗体 → 斜体 → 删除线 → 行内码 → 高亮」
/// 输出；有序列表起始编号通过节点 metadata 保留（见 [kOrderedStartMetadata]）。
/// 序列化时的块「容器归属」，只用来决定块之间要不要补空行。
///
/// 列表项与引用行都是「可以被下一行续写」的容器：它们后面直接跟普通正文
/// 时，任何按 CommonMark 解析的消费方都会把正文算进容器里。
enum _BlockFlow { none, list, quote, block }

_BlockFlow _flowOf(DocumentNode node) {
  if (node is ListItemNode || node is TaskNode) {
    return _BlockFlow.list;
  }
  if (node is ParagraphNode &&
      node.getMetadataValue(NodeMetadata.blockType) == blockquoteAttribution) {
    return _BlockFlow.quote;
  }
  return _BlockFlow.block;
}

String serializeDocumentToXiaojiMarkdown(Document document) {
  final out = StringBuffer();
  // 每一层列表项的「标记宽度」（如 `1. `=3、`- `=2）。CommonMark 要求
  // 子项缩进 ≥ 父项标记宽度，固定两个空格在 `2. ` 之类的父项下会被当成
  // 续行而不是子列表（实测），所以缩进按各级标记宽度累加。
  final markerWidths = <int>[];

  /// 待写入的空行数量（空段落 → 一行空行，末尾的自动丢弃）。
  ///
  /// 之前直接跳过空段落，导致「附件和图片之间手动留的空白行」一存一读
  /// 就消失（用户反馈）。这里把空段落累积成空行，只在其后还有内容时
  /// 写出，末尾空段落不写盘。
  var pendingBlanks = 0;

  /// 上一个写出的块属于哪种「容器」。
  ///
  /// 列表项 / 引用行后面紧跟普通块时**必须补一个空行**，否则回读会被
  /// 按 lazy continuation 并进前一块（实测：`- 项` 下面直接写正文，
  /// 重开笔记后正文变成列表项里的第二行）。
  _BlockFlow lastFlow = _BlockFlow.none;

  String indentForDepth(int depth) {
    var width = 0;
    for (var i = 0; i < depth && i < markerWidths.length; i++) {
      width += markerWidths[i];
    }
    return ' ' * width;
  }

  void write(String line) {
    if (out.isNotEmpty) {
      out.write('\n');
    }
    out.write(line);
  }

  for (final node in document) {
    // 普通空段落：记一笔空行，等下一个内容块出现时一起写出。
    if (node is ParagraphNode &&
        node.text.isEmpty &&
        (node.getMetadataValue(NodeMetadata.blockType) ??
                paragraphAttribution) ==
            paragraphAttribution) {
      if (out.isNotEmpty) {
        pendingBlanks += 1;
      }
      continue;
    }
    final _BlockFlow flow = _flowOf(node);
    // 容器边界：列表 / 引用与别的块相邻时必须空一行。
    //  - 列表项、引用行都是「可被下一行续写」的容器，后面直接接普通块会
    //    被并进容器（实测：`- 项\n正文` 重开后正文变成列表项的第二行）；
    //  - 列表前面同理：非 1 起始的有序列表、空列表项都不能打断段落，
    //    紧贴正文时整段列表会被读成正文的一行。
    if (lastFlow != _BlockFlow.none &&
        flow != lastFlow &&
        pendingBlanks < 1 &&
        (lastFlow == _BlockFlow.list ||
            lastFlow == _BlockFlow.quote ||
            flow == _BlockFlow.list)) {
      pendingBlanks = 1;
    }
    // 分隔线与表格前面必须空行：
    //  - `正文\n---` 会被 CommonMark 和内核都读成 setext 二级标题，
    //    用户画的分隔线消失、正文变成大标题（实测）；
    //  - 管道表格不能打断段落，紧跟正文时表头会被并进上一段。
    if ((node is HorizontalRuleNode || node is TableBlockNode) &&
        lastFlow != _BlockFlow.none &&
        pendingBlanks < 1) {
      pendingBlanks = 1;
    }
    if (pendingBlanks > 0) {
      for (var i = 0; i < pendingBlanks; i++) {
        write('');
      }
      pendingBlanks = 0;
    }
    lastFlow = flow;
    if (node is ListItemNode) {
      // 深度回浅：弹出多余层级。
      while (markerWidths.length > node.indent) {
        markerWidths.removeLast();
      }
      final indent = indentForDepth(node.indent);
      if (node.type == ListItemType.ordered) {
        // 编号 = run 起始编号 + 层内序号 - 1（`5.` 开头不会再被写成 `1.`）。
        final ({int ordinal, int start})? number =
            orderedListItemNumber(document, node);
        final int value =
            number == null ? 1 : number.start + number.ordinal - 1;
        final marker = '$value. ';
        markerWidths.add(marker.length);
        write('$indent$marker${_inlineMarkdown(node.text)}');
      } else {
        markerWidths.add('- '.length);
        write('$indent- ${_inlineMarkdown(node.text)}');
      }
      continue;
    }
    if (node is TaskNode) {
      while (markerWidths.length > node.indent) {
        markerWidths.removeLast();
      }
      // 父级可能是非列表块（栈被清空）：补齐缺失层级的标记宽度，
      // 否则 `indentForDepth` 会算出 0，嵌套待办写回后变成顶层。
      while (markerWidths.length < node.indent) {
        markerWidths.add('- '.length);
      }
      final mark = node.isComplete ? 'x' : ' ';
      // markdown 解析器给任务文本带前导换行（实测），trim 掉。
      final text = _inlineMarkdown(node.text).trim();
      write('${indentForDepth(node.indent)}- [$mark] $text');
      // 待办行也是列表项：压入自身标记宽度，子项才能算对缩进。
      markerWidths.add('- '.length);
      continue;
    }
    // 非列表块：清空层级状态。
    markerWidths.clear();
    if (node is ImageNode) {
      write('![${node.altText}](${node.imageUrl})');
      continue;
    }
    if (node is HorizontalRuleNode) {
      write('---');
      continue;
    }
    if (node is TableBlockNode) {
      final String? table = _tableMarkdown(node);
      if (table != null) {
        write(table);
        // 表格后面必须留一个空行：管道表格没有「空行结束」语法，紧跟着
        // 写下一段正文，重新解析时会被当成表格的最后一行吞掉。
        // 用 pendingBlanks 而不是立刻写，末尾表格不会多出空行。
        pendingBlanks = 1;
      }
      continue;
    }
    if (node is ParagraphNode) {
      final blockType = node.getMetadataValue('blockType');
      final plain = node.text.toPlainText();
      if (blockType == header1Attribution) {
        write('# ${_inlineMarkdown(node.text)}');
        continue;
      }
      if (blockType == header2Attribution) {
        write('## ${_inlineMarkdown(node.text)}');
        continue;
      }
      if (blockType == header3Attribution) {
        write('### ${_inlineMarkdown(node.text)}');
        continue;
      }
      if (blockType == header4Attribution) {
        write('#### ${_inlineMarkdown(node.text)}');
        continue;
      }
      if (blockType == header5Attribution) {
        write('##### ${_inlineMarkdown(node.text)}');
        continue;
      }
      if (blockType == header6Attribution) {
        write('###### ${_inlineMarkdown(node.text)}');
        continue;
      }
      if (blockType == blockquoteAttribution) {
        // 引用的每一行都要带 `> `：只给首行加前缀时，后续行靠 CommonMark
        // 的 lazy continuation 才勉强算引用，但任何按行解析的消费方（列表
        // 摘要的引用块分组）都会把它当成普通段落（实测首页引用的第二行
        // 掉出蓝底块）。
        // 嵌套层级来自解析时记下的元数据（见 [kQuoteDepthMetadata]）。
        final int depth =
            ((node.getMetadataValue(kQuoteDepthMetadata) as int?) ?? 1)
                .clamp(1, 6);
        final String prefix = '${List<String>.filled(depth, '>').join(' ')} ';
        for (final line in _inlineMarkdown(node.text).split('\n')) {
          write('$prefix$line');
        }
        continue;
      }
      if (blockType == codeAttribution) {
        // 解析阶段的合成换行已经在 [_stripCodeFenceTrailingNewline] 去掉，
        // 这里不能再删：用户有意留在末尾的空行（文本以 `\n` 结尾）要原样
        // 写回，否则「围栏内回车再退出」时那一行会丢。
        final String language =
            (node.getMetadataValue(kCodeLanguageMetadata) as String?)?.trim() ??
                '';
        final String fence = _codeFenceFor(plain);
        write('$fence$language');
        for (final line in plain.split('\n')) {
          write(line);
        }
        write(fence);
        continue;
      }
      // 普通段落：空段落跳过（不产出空行，存储保持紧凑）。
      if (plain.isEmpty) {
        continue;
      }
      write(_inlineMarkdown(node.text));
      continue;
    }
    // 未知节点类型：尽力输出纯文本，绝不丢字。
    if (node is TextNode) {
      final text = _inlineMarkdown(node.text);
      if (text.isNotEmpty) {
        write(text);
      }
    }
  }

  // 兜底：哨兵只用于解析期占位，绝不能写进用户文件。
  // 正常路径在 _splitSentinelParagraphs 已全部还原成空段落；这里再剥一次，
  // 避免未来新增节点类型时哨兵泄漏成「☒」乱码。
  return out.toString().replaceAll(_blankParagraphSentinel, '');
}

/// 代码围栏长度：内容里最长的一串反引号再加 1，至少 3。
///
/// 例：代码里本身有 ``` 时输出 ````（4 个），解析器就不会提前闭合。
String _codeFenceFor(String content) {
  var length = 3;
  for (final RegExpMatch match
      in RegExp(r'^[ \t]*(`{3,})', multiLine: true).allMatches(content)) {
    final int run = match.group(1)!.length + 1;
    if (run > length) {
      length = run;
    }
  }
  return '`' * length;
}

/// 表格 → GFM 管道表格。
///
/// super_editor 的表格模型只存单元格文本与对齐，没有合并单元格；表头
/// 固定是第 0 行，必须写出分隔行，否则重新解析会退化成普通段落。
String? _tableMarkdown(TableBlockNode node) {
  if (node.rowCount == 0 || node.columnCount == 0) {
    return null;
  }
  final int columns = node.columnCount;
  final List<List<String>> rows = <List<String>>[
    for (int r = 0; r < node.rowCount; r++)
      <String>[
        for (int c = 0; c < columns; c++)
          _tableCellMarkdown(node.getCell(rowIndex: r, columnIndex: c)),
      ],
  ];
  final StringBuffer buffer = StringBuffer('| ${rows.first.join(' | ')} |');
  // 对齐信息存在单元格的 textAlign 上。有数据行时沿用第 1 行（内核解析
  // 后表头默认带 center，不能当作用户设置，否则每次保存都会改写分隔行）；
  // 只有表头一行的表格读表头，否则用户给标题栏设的对齐一重开就丢。
  Object? alignOf(int column) {
    if (node.rowCount > 1) {
      return node
          .getCell(rowIndex: 1, columnIndex: column)
          .metadata[TextNodeMetadata.textAlign];
    }
    final Object? header = node
        .getCell(rowIndex: 0, columnIndex: column)
        .metadata[TextNodeMetadata.textAlign];
    return header == 'left' || header == 'right' ? header : null;
  }

  final List<String> separators = <String>[
    for (int c = 0; c < columns; c++) _tableSeparator(alignOf(c)),
  ];
  buffer.write('\n| ${separators.join(' | ')} |');
  for (int r = 1; r < rows.length; r++) {
    buffer.write('\n| ${rows[r].join(' | ')} |');
  }
  return buffer.toString();
}

/// 单元格里的换行与裸 `|` 会破坏管道语法，换成 `<br>` 与转义；行内样式保留。
///
/// `<br>` 是 GFM 表格里表达单元格内换行的事实标准（语雀 / 飞书 / GitHub
/// 都是这么导出的），解析时会还原成换行。
String _tableCellMarkdown(TextNode cell) {
  return _inlineMarkdown(cell.text)
      .replaceAll('|', r'\|')
      .replaceAll('\n', '<br>')
      .trim();
}

/// 分隔行：`:---` 左对齐、`:---:` 居中、`---:` 右对齐、`---` 默认。
String _tableSeparator(Object? align) {
  return switch (align) {
    'center' => ':---:',
    'right' => '---:',
    'left' => ':---',
    _ => '---',
  };
}

/// 把 [AttributedText] 的行内样式重建回 markdown 记号。
///
/// 逐字符扫描：相邻字符的样式集合变化处输出标记的进入/退出符号。
/// 支持粗体、斜体、删除线、行内码、链接（链接用 getAttributedRange
/// 拿整段区间，一次性输出 `[文本](url)`，文本内部的样式递归处理）。
String _inlineMarkdown(AttributedText attributed) {
  return _inlineRange(attributed, 0, attributed.toPlainText().length);
}

/// [_inlineMarkdown] 的区间版本。
///
/// [skipLink] 用于「链接文字内部的样式」：递归时要把外层这个链接本身
/// 跳过，否则会无限递归。
/// [inherited] 是外层已经打开的标记：内层沿用、不重复写也不提前关闭，
/// 这样 `**前面 [链接](url) 后面**` 不会被拆成两段各自闭合的 `**`。
String _inlineRange(
  AttributedText attributed,
  int from,
  int to, {
  LinkAttribution? skipLink,
  List<Attribution> inherited = const <Attribution>[],
}) {
  final plain = attributed.toPlainText();
  final spans = attributed.spans;
  final out = StringBuffer();

  // 行内码不在表里：它是「叶子」样式，由下面的代码分支自己写一对围栏
  // （内容里的反引号需要更长的围栏），不能当普通开关标记处理。
  final markerOrder = <Attribution, String>{
    boldAttribution: '**',
    italicsAttribution: '*',
    strikethroughAttribution: '~~',
    highlightAttribution: '==',
  };

  var openMarkers = <Attribution>[...inherited];

  /// 标记边界处被推迟的空白。
  ///
  /// `**前面 **后面` 里的 `**` 前面是空格，按 CommonMark 的 flanking 规则
  /// 不能闭合，会原样显示两个星号（用户看到的是「加粗失效还多了符号」）。
  /// 所以空白先攒在这里：闭合标记写完再补空白，打开标记之前先补空白。
  final pendingWs = StringBuffer();

  void flushWs() {
    if (pendingWs.isEmpty) {
      return;
    }
    out.write(pendingWs.toString());
    pendingWs.clear();
  }

  var i = from;
  while (i < to) {
    final LinkAttribution? linkHere = spans
        .getAllAttributionsAt(i)
        .whereType<LinkAttribution>()
        .where((LinkAttribution link) => link != skipLink)
        .firstOrNull;
    final List<Attribution> actual = spans
        .getAllAttributionsAt(i)
        .where((a) => markerOrder.containsKey(a))
        .toList();
    // 继承进来的标记在内层始终算「已打开」：内层不重复写、也不提前关。
    final current = <Attribution>[
      ...inherited,
      for (final a in actual)
        if (!inherited.contains(a)) a,
    ];

    /// 把标记状态推到 [next]：先关不再需要的（逆序），再开新增的（正序）。
    void syncMarkers(List<Attribution> next) {
      if (_sameSet(next, openMarkers)) {
        return;
      }
      for (final marker in openMarkers.reversed) {
        if (!next.contains(marker)) {
          out.write(markerOrder[marker]);
        }
      }
      // 被推迟的空白补在关闭之后：`**前面 **` 里的 `**` 前面是空格，
      // 按 flanking 规则不能闭合，会原样显示星号。
      flushWs();
      for (final marker in markerOrder.keys) {
        if (next.contains(marker) && !openMarkers.contains(marker)) {
          out.write(markerOrder[marker]);
        }
      }
      openMarkers = next;
    }

    if (linkHere != null) {
      // 强调标记写在方括号外面（`**[链接](url)**` 合法，且能保住链接文字
      // 的字重）；行内码由递归里的代码分支写在方括号内部，否则整段会变成
      // 行内码、链接语法原样显示。
      syncMarkers(current);
      final range = spans.getAttributedRange({linkHere}, i);
      final start = range.start.clamp(0, plain.length);
      final end = (range.end + 1).clamp(0, plain.length);
      final inner = plain.substring(start, end);
      final String title =
          linkHere is XiaojiLinkAttribution ? linkHere.title : '';
      // 裸链接（文字就是地址、且没有 title）：按裸地址写回。自动识别出来
      // 的链接若写成 [url](url)，用户每保存一次源码就被改一遍。
      if (title.isEmpty && inner == linkHere.plainTextUri) {
        flushWs();
        out.write(inner);
        i = end;
        continue;
      }
      final String suffix =
          title.isEmpty ? '' : ' "${title.replaceAll('"', r'\"')}"';
      // 链接文字内部的样式（如 `[**粗**](url)`）在这里递归重建。
      final String innerMarkdown = _inlineRange(
        attributed,
        start,
        end,
        skipLink: linkHere,
        inherited: openMarkers,
      );
      flushWs();
      out.write('[$innerMarkdown](${linkHere.plainTextUri}$suffix)');
      i = end;
      continue;
    }

    // 非链接字符：先把标记状态同步到当前位置，再处理叶子/普通字符。
    syncMarkers(current);

    // 行内码整段输出：内容里自带反引号时要用更长的围栏，
    // 否则 ``a `b` c`` 会被写成 `a `b` c`，下次解析直接断掉。
    if (spans.hasAttributionAt(i, attribution: codeAttribution)) {
      var end = i;
      while (end < to &&
          spans.hasAttributionAt(end, attribution: codeAttribution)) {
        end++;
      }
      final String content = plain.substring(i, end);
      var longest = 0;
      for (final RegExpMatch run in RegExp(r'`+').allMatches(content)) {
        if (run.group(0)!.length > longest) {
          longest = run.group(0)!.length;
        }
      }
      final String fence = '`' * (longest + 1);
      // CommonMark：内容首尾是反引号时，围栏与内容之间各留一个空格。
      final String pad =
          content.startsWith('`') || content.endsWith('`') ? ' ' : '';
      flushWs();
      out.write('$fence$pad$content$pad$fence');
      i = end;
      continue;
    }

    final String ch = plain[i];
    if (ch.trim().isEmpty) {
      // 空白先攒着：它到底是留在标记里还是标记外，取决于下一个字符的样式。
      pendingWs.write(ch);
    } else {
      flushWs();
      if (_needsLiteralEscape(plain, i, current)) {
        out.write(r'\');
      }
      out.write(ch);
    }
    i++;
  }
  for (final marker in openMarkers.reversed) {
    if (!inherited.contains(marker)) {
      out.write(markerOrder[marker]);
    }
  }
  flushWs();
  return out.toString();
}

/// 这个字符是不是「普通正文里的语法字符」，需要转义后才不会在下次
/// 解析时被当成格式标记。
///
/// 例：用户输入的 `*斜体*` 如果并没有斜体属性（是用 `\*` 转义输入的），
/// 原样写回会变成真斜体 —— 必须输出 `\*斜体\*`。被对应属性覆盖的字符
/// 本来就会被包在标记里，不再单独转义。
bool _needsLiteralEscape(String text, int index, List<Attribution> active) {
  final String ch = text[index];
  switch (ch) {
    case r'\':
    case '`':
      return true;
    case '*':
      return !active.contains(boldAttribution) &&
          !active.contains(italicsAttribution);
    case '~':
      return !active.contains(strikethroughAttribution);
    case '=':
      if (active.contains(highlightAttribution)) {
        return false;
      }
      final bool prev = index > 0 && text[index - 1] == '=';
      final bool next = index + 1 < text.length && text[index + 1] == '=';
      return prev || next;
    default:
      return false;
  }
}

bool _sameSet(List<Attribution> a, List<Attribution> b) {
  if (a.length != b.length) {
    return false;
  }
  for (final item in a) {
    if (!b.contains(item)) {
      return false;
    }
  }
  return true;
}
