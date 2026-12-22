import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/util/share_file_name.dart';

void main() {
  test('分享名取正文首个非空行并去掉 Markdown 记号', () {
    expect(shareFileBaseName('\n# 周五回顾\n\n正文'), '周五回顾');
    expect(shareFileBaseName('- [ ] **买** [牛奶](https://x)'), '买 牛奶');
    expect(shareFileBaseName('> 引用内容\n第二行'), '引用内容');
  });

  test('图片与代码围栏不产生文件名，空正文回退小记', () {
    expect(shareFileBaseName('![](assets/a.png)\n\n真正标题'), '真正标题');
    expect(shareFileBaseName('```dart\nvoid main() {}\n```'), '小记');
    expect(shareFileBaseName(' \n '), '小记');
  });

  test('清理非法字符并限制 60 个字符', () {
    expect(shareFileBaseName('a/b\\c:d*e?f"g<h>i|j'), 'a b c d e f g h i j');
    expect(shareFileBaseName('x' * 100), 'x' * 60);
  });
}
