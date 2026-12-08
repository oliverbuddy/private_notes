import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/util/text_stats.dart';

/// 字数口径：中文按字、英文按词，标点与空白不计。
void main() {
  group('countWords', () {
    test('纯中文逐字计', () {
      expect(countWords('今天天气不错'), 6);
    });

    test('英文按词计，标点不算', () {
      expect(countWords('Hello, Flutter world!'), 3);
    });

    test('中英混排各自计', () {
      // 用 / 写 / 小 / 记 = 4 字，Flutter = 1 个词。
      expect(countWords('用 Flutter 写小记'), 5);
    });

    test('数字串算一个词', () {
      expect(countWords('2026 年'), 1 + 1);
    });

    test('只有空白或标点时为 0', () {
      expect(countWords(''), 0);
      expect(countWords('   \n\t '), 0);
      expect(countWords('，。！？'), 0);
    });
  });

  group('countLines', () {
    test('只数有内容的行', () {
      expect(countLines('第一行\n\n第三行\n   \n第五行'), 3);
    });

    test('空文本为 0', () {
      expect(countLines(''), 0);
    });
  });

  group('formatWordCount', () {
    test('一万以内报精确值', () {
      expect(formatWordCount(0), '0 字');
      expect(formatWordCount(9999), '9999 字');
    });

    test('超过一万报万字', () {
      expect(formatWordCount(12345), '1.2 万字');
      expect(formatWordCount(123456), '12 万字');
    });
  });
}
