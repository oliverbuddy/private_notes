import 'package:flutter/painting.dart';

/// 把 [query] 在 [text] 里的每一处命中包成带底色的 span。
///
/// 只加底色、不改颜色也不加粗 —— 搜索结果里颜色一旦变化，
/// 整屏会花掉，用户反而看不出哪段是命中。
List<TextSpan> highlightSpans({
  required String text,
  required String query,
  required TextStyle style,
  required Color highlightColor,
}) {
  final needle = query.trim();
  if (needle.isEmpty) {
    return <TextSpan>[TextSpan(text: text, style: style)];
  }

  final loweredText = text.toLowerCase();
  final loweredNeedle = needle.toLowerCase();
  final spans = <TextSpan>[];
  var cursor = 0;

  while (cursor < text.length) {
    final hit = loweredText.indexOf(loweredNeedle, cursor);
    if (hit < 0) {
      spans.add(TextSpan(text: text.substring(cursor), style: style));
      break;
    }
    if (hit > cursor) {
      spans.add(TextSpan(text: text.substring(cursor, hit), style: style));
    }
    final end = hit + needle.length;
    spans.add(
      TextSpan(
        text: text.substring(hit, end),
        style: style.copyWith(backgroundColor: highlightColor),
      ),
    );
    cursor = end;
  }

  if (spans.isEmpty) {
    spans.add(TextSpan(text: text, style: style));
  }
  return spans;
}

/// 搜索结果摘要的取样：命中不在开头时，从命中所在行截取。
///
/// 首页卡片默认只显示正文开头。长笔记里关键词出现在第 20 行时，卡片上
/// 既看不到关键词、也看不出为什么命中，用户只能点进去重找一遍。
/// 这里把起点挪到命中附近，并在首尾加省略号表示「截取」。
///
/// 命中只在标题/标签里（正文没有这个词）时原样返回开头——那种情况卡片
/// 上方的标题已经带高亮了。
///
/// [maxChars] 给摘要一个上限：不截断的话，一张卡片会把整篇长文塞进
/// `Text`，每次搜索输入都要重新排版几十 KB。
String searchSnippet(
  String text,
  String query, {
  int contextLines = 1,
  int maxChars = 600,
}) {
  final String needle = query.trim();
  if (needle.isEmpty || text.isEmpty) {
    return text;
  }
  final int hit = text.toLowerCase().indexOf(needle.toLowerCase());
  if (hit <= 0) {
    // hit == 0：命中就在开头；hit < 0：正文里没有，保持原文。
    return _clip(text, 0, maxChars);
  }
  int start = text.lastIndexOf('\n', hit);
  start = start < 0 ? 0 : start + 1;
  // 往上带一行上下文，摘要不至于只剩半句话。
  for (var i = 0; i < contextLines; i++) {
    if (start <= 1) {
      start = 0;
      break;
    }
    final int prev = text.lastIndexOf('\n', start - 2);
    start = prev < 0 ? 0 : prev + 1;
  }
  final String clipped = _clip(text, start, maxChars);
  return start == 0 ? clipped : '…$clipped';
}

/// 从 [start] 起截最多 [maxChars] 个字符，尽量断在最后一个换行处。
String _clip(String text, int start, int maxChars) {
  if (maxChars <= 0 || text.length - start <= maxChars) {
    return start == 0 ? text : text.substring(start);
  }
  final int limit = start + maxChars;
  final int lineBreak = text.lastIndexOf('\n', limit);
  final int end = lineBreak > start ? lineBreak : limit;
  return '${text.substring(start, end)}…';
}
