/// 正文字数 / 行数统计。
///
/// 口径按中文写作软件的习惯：中日韩字符每字算一个词，连续的拉丁字母或
/// 数字算一个词（`flutter 3.14` = 3 个词），标点与空白不计。与 Typora
/// 的「字数」同一量级即可 —— 用户看的是「这篇大概多长」，不是精确分词。
library;

/// 中日韩字符（含假名、韩文音节）：这些语言按「字」计数。
final RegExp _cjk = RegExp(
  r'[\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF\u3040-\u30FF\uAC00-\uD7AF]',
);

/// 连续的拉丁字母 / 数字（一个英文单词、一个数字）。
final RegExp _latinWord = RegExp(r'[A-Za-z0-9]+');

/// 字数：中日韩字符逐字计，其余按英文单词 / 数字计。
int countWords(String text) {
  if (text.trim().isEmpty) {
    return 0;
  }
  final int cjkCount = _cjk.allMatches(text).length;
  // 把中日韩字符换成空格再数拉丁词，避免「中文里夹一个词」被算两次。
  final String rest = text.replaceAll(_cjk, ' ');
  return cjkCount + _latinWord.allMatches(rest).length;
}

/// 行数：只数有内容的行（全空白的行不算）。
int countLines(String text) {
  if (text.isEmpty) {
    return 0;
  }
  return text
      .split('\n')
      .where((String line) => line.trim().isNotEmpty)
      .length;
}

/// 字数的展示文案：一万以内报精确值，超过报「x.x 万字」。
String formatWordCount(int words) {
  if (words < 10000) {
    return '$words 字';
  }
  final double wan = words / 10000;
  return '${wan.toStringAsFixed(wan < 10 ? 1 : 0)} 万字';
}
