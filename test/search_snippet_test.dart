import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/util/text_highlight.dart';

/// 搜索结果摘要取样：卡片上必须看得见命中的那一行。
void main() {
  group('searchSnippet', () {
    test('命中在第一行：原样返回', () {
      const String text = 'flutter 入门\n第二行';
      expect(searchSnippet(text, 'flutter'), text);
    });

    test('命中在很后面：从命中行的上一行开始截取，并加省略号', () {
      const String text = '第一行\n第二行\n第三行\n这里有 flutter 关键词\n第五行';
      final String snippet = searchSnippet(text, 'flutter');
      expect(snippet.startsWith('…'), isTrue, reason: '要让人知道上面还有内容');
      expect(snippet, contains('flutter'));
      expect(snippet, contains('第三行'), reason: '带一行上文，摘要不至于只剩半句');
      expect(snippet, isNot(contains('第一行')));
    });

    test('正文里没有这个关键词：原样返回（说明命中在标题/标签里）', () {
      const String text = '正文内容\n与关键词无关';
      expect(searchSnippet(text, '标签词'), text);
    });

    test('超长文本按 maxChars 截断，避免整篇塞进卡片', () {
      final String text = List<String>.generate(200, (int i) => '第 $i 行').join('\n');
      final String snippet = searchSnippet(text, '第 10 行', maxChars: 60);
      expect(snippet.length, lessThan(80));
      expect(snippet, contains('第 10 行'));
      expect(snippet.endsWith('…'), isTrue);
    });

    test('空查询 / 空文本都不改内容', () {
      expect(searchSnippet('正文', '   '), '正文');
      expect(searchSnippet('', 'flutter'), '');
    });
  });
}
