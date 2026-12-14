import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/home/note_tile_comfortable.dart';
import 'package:xiaoji/models/note.dart';
import 'package:xiaoji/theme/app_theme.dart';

/// 列表卡片间距：摘要里的空行必须折叠，不能按整行高撑开。
///
/// 用户反馈「列表卡片间距太大」：以前一个空行按 16×1.6=25.6 的高度
/// 铺开，连续两个空行就吃掉两行预算，卡片看起来又空又散。
Future<double> _tileHeight(WidgetTester tester, String id, String body) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        // 真机里卡片在列表里拿的是「无限高度」约束，高度由内容决定；
        // 用 ListView 复现，否则 Column 会撑满屏幕，量到的高度恒为屏高。
        body: ListView(
          children: <Widget>[
            SizedBox(
              width: 360,
              child: NoteTileComfortable(
                note: Note(
                  id: id,
                  created: DateTime(2026, 12, 12, 9),
                  updated: DateTime(2026, 12, 12, 9),
                  body: body,
                ),
                thumbnailPaths: const <String>[],
                onTap: () {},
                onLongPress: () {},
              ),
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester.getSize(find.byType(NoteTileComfortable)).height;
}

void main() {
  testWidgets('连续空行折叠成一个 6dp 缝隙，不按整行撑开', (WidgetTester tester) async {
    final double tight = await _tileHeight(tester, 'tight', '第一段\n第二段');
    final double loose = await _tileHeight(tester, 'loose', '第一段\n\n\n\n第二段');

    // 旧行为：3 个空行 = 3×25.6 ≈ 77dp。折叠后只留一个 6dp 缝隙。
    expect(
      loose - tight,
      lessThan(20),
      reason: '空行仍在撑高卡片（tight=$tight, loose=$loose）',
    );
  });

  testWidgets('五段正文不会被空行顶出预算', (WidgetTester tester) async {
    final double height = await _tileHeight(
      tester,
      'many',
      '一\n\n二\n\n三\n\n四\n\n五',
    );
    // 5 段各 1 行 + 4 个 6dp 缝隙 + 卡片上下内边距/元信息行：
    // 一旦空行按整行算，这里会接近 400。
    expect(
      height,
      lessThan(300),
      reason: '五段正文的卡片高度异常（height=$height）',
    );
  });
}
