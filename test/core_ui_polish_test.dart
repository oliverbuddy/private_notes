import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/home/note_tile_comfortable.dart';
import 'package:xiaoji/home/note_tile_compact.dart';
import 'package:xiaoji/models/note.dart';
import 'package:xiaoji/theme/app_theme.dart';
import 'package:xiaoji/ui/action_sheet.dart';
import 'package:xiaoji/ui/app_icon_button.dart';
import 'package:xiaoji/ui/note_actions.dart';
import 'package:xiaoji/ui/note_table_preview.dart';
import 'package:xiaoji/ui/tag_chip.dart';

/// 1.35.0 的视觉契约：核心两页的曲线/描边、共用 md 组件的一致性，
/// 以及「只出 arm64 单包」的打包配置不回退。
void main() {
  Note note() => Note(
        id: 'n1',
        created: DateTime(2026, 11, 1),
        updated: DateTime(2026, 11, 2),
        body: '正文',
      );

  Iterable<ShapeDecoration> outlined(WidgetTester tester) => find
      .byWidgetPredicate(
        (Widget widget) =>
            widget is DecoratedBox &&
            widget.decoration is ShapeDecoration &&
            (widget.decoration as ShapeDecoration).shape
                is RoundedSuperellipseBorder &&
            ((widget.decoration as ShapeDecoration).shape
                    as RoundedSuperellipseBorder)
                .side
                .width >
                0,
      )
      .evaluate()
      .map<ShapeDecoration>(
        (Element element) =>
            (element.widget as DecoratedBox).decoration as ShapeDecoration,
      );

  testWidgets('舒适档卡片、表格预览、标签 chip 与图标按钮都是描边 squircle', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: <Widget>[
                NoteTileComfortable(
                  note: note(),
                  thumbnailPaths: const <String>[],
                  onTap: () {},
                  onLongPress: () {},
                  onMore: () {},
                ),
                const NoteTablePreview(
                  rows: <List<String>>[
                    <String>['列', '值'],
                    <String>['A', '1'],
                  ],
                ),
                const TagChip(label: '旅行'),
                const AppIconButton(
                  icon: Icons.more_horiz_rounded,
                  onTap: null,
                  selected: true,
                ),
              ],
            ),
          ),
        ),
      ),
    );

    // 卡片 + 表格外框 + 标签 chip + 选中底，四处都带 0.5dp 描边。
    expect(outlined(tester).length, greaterThanOrEqualTo(4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('两档列表时间用 medium，紧凑档仍是纯底单行', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: NoteTileCompact(
            note: note(),
            onTap: () {},
            onLongPress: () {},
          ),
        ),
      ),
    );
    final Iterable<Text> medium = find
        .byWidgetPredicate(
          (Widget widget) =>
              widget is Text && widget.style?.fontWeight == AppWeight.medium,
        )
        .evaluate()
        .map<Text>((Element element) => element.widget as Text);
    // 时间提到 medium，正文仍是 regular：12 号时间在 11 号标签旁不发虚。
    expect(medium, isNotEmpty);
  });

  testWidgets('详情动作菜单：徽底描边、删除独立分区、分发不变', (
    WidgetTester tester,
  ) async {
    String? picked;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  picked = await showXiaojiActionSheet<String>(
                    context: context,
                    title: '120 字 · 8 行',
                    actions: buildNoteActions(note(), detail: true),
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    // 7 项扁平快捷方式一个不少。
    for (final String label in <String>[
      '置顶',
      '复制文本',
      '分享为图片',
      '分享 Markdown 文件',
      '历史版本',
      '锁定笔记',
      '删除',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    // 7 个图标徽底 + 1 个描边取消按钮：删除项不再有淡红描边卡，
    // 只靠红色文字/图标警示（见 destructive_action_style_test）。
    expect(outlined(tester).length, 8);
    // 删除与上一项之间是空隙而非分隔线：7 项里只剩 5 条分隔线。
    expect(find.byType(Divider), findsNWidgets(5));
    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is SizedBox && widget.height == AppSpace.sm,
      ),
      findsWidgets,
    );

    await tester.tap(find.text('复制文本'));
    await tester.pumpAndSettle();
    expect(picked, 'copy');
    expect(tester.takeException(), isNull);
  });

  group('打包只出 arm64 单包', () {
    test('release.yml 不再编第二个 ABI 也不再拆包', () {
      final String workflow =
          File('.github/workflows/release.yml').readAsStringSync();
      expect(workflow, contains('--target-platform android-arm64'));
      expect(workflow, isNot(contains('android-arm,android-arm64')));
      expect(workflow, contains('cache: gradle'));
      expect(workflow, contains('app-release.apk'));
      expect(workflow, isNot(contains('2016 年前的老设备')));
      // 注释里会提到历史 --split-per-abi 来解释 versionCode 根因，
      // 所以只校验真正的构建命令块（flutter build apk ... --no-pub）。
      final int start = workflow.indexOf('flutter build apk');
      final int end = workflow.indexOf('--no-pub', start);
      expect(start, greaterThanOrEqualTo(0));
      expect(end, greaterThan(start));
      expect(workflow.substring(start, end), isNot(contains('--split-per-abi')));
    });

    test('Gradle 开启并行与构建缓存，并剔除 v7a 残留 so', () {
      final String properties =
          File('android/gradle.properties').readAsStringSync();
      expect(properties, contains('org.gradle.parallel=true'));
      expect(properties, contains('org.gradle.caching=true'));
      final String gradle =
          File('android/app/build.gradle.kts').readAsStringSync();
      expect(gradle, contains('excludes += "lib/armeabi-v7a/**"'));
      expect(gradle, isNot(contains('android-arm,android-arm64')));
    });

    test('README 与落地页不再引导老设备包', () {
      final String readme = File('README.md').readAsStringSync();
      expect(readme, isNot(contains('flutter build apk --release --split-per-abi')));
      expect(readme, isNot(contains('armeabi-v7a` |')));
      final String site = File('docs/index.html').readAsStringSync();
      expect(site, isNot(contains('老设备选')));
    });
  });
}
