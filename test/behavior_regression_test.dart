import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/data/note_repository.dart';
import 'package:xiaoji/data/note_store.dart';
import 'package:xiaoji/editor/block.dart';
import 'package:xiaoji/editor/widgets/image_block_view.dart';
import 'package:xiaoji/home/home_page.dart';
import 'package:xiaoji/home/note_tile_comfortable.dart';
import 'package:xiaoji/models/note.dart';
import 'package:xiaoji/settings/tags_page.dart';
import 'package:xiaoji/theme/app_theme.dart';

/// 核心行为回归：
/// - 有序列表插入/删除一行后自动重新编号；
/// - 删除标签只摘标签，不动正文与修改时间。
Future<void> _pumpFrames(WidgetTester tester, {int frames = 6}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

/// 临时笔记目录（真实的 `Xiaoji` 根目录）。
Directory _tempRoot(String prefix) {
  final tempDir = Directory.systemTemp.createTempSync(prefix);
  addTearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });
  return Directory('${tempDir.path}/Xiaoji');
}

void main() {
  group('有序列表编号重排', () {
    test('删除一行后后面的编号顺延', () {
      final cursor = OrderedListNumberingCursor();
      final result = cursor.apply('1. 一\n3. 三\n4. 四');
      expect(result, isNotNull);
      expect(result!.text, '1. 一\n2. 三\n3. 四');
      expect(result.numberChanges.keys.toList(), <int>[1, 2]);
    });

    test('编号本来就连续时不产生任何改动', () {
      final cursor = OrderedListNumberingCursor();
      expect(cursor.apply('1. 一\n2. 二\n3. 三'), isNull);
    });

    test('空行会断开列表，不改远处的内容', () {
      final cursor = OrderedListNumberingCursor();
      expect(cursor.apply('1. 一\n\n5. 五'), isNull);
    });

    test('跨块继续：回车拆块后编号仍然连续', () {
      final cursor = OrderedListNumberingCursor();
      expect(cursor.apply('1. 一\n2. 二'), isNull);
      final result = cursor.apply('4. 四');
      expect(result, isNotNull);
      expect(result!.text, '3. 四');
    });

    test('普通段落断开列表，下一组重新起编号', () {
      final cursor = OrderedListNumberingCursor();
      cursor.apply('1. 一');
      expect(cursor.apply('普通段落'), isNull);
      expect(cursor.apply('9. 九'), isNull);
    });
  });

  test('删除标签只摘标签，不动正文和修改时间', () async {
    final root = _tempRoot('xiaoji_tag_del_');
    final store = await NoteStore.openAt(root);
    final repository = NoteRepository(store);
    final DateTime updated = DateTime(2026, 11, 1, 8, 0);
    await repository.upsert(
      Note(
        id: 'a',
        created: updated,
        updated: updated,
        tags: const <String>['读书', '想法'],
        body: '第一条',
      ),
    );
    await repository.upsert(
      Note(
        id: 'b',
        created: updated,
        updated: updated,
        tags: const <String>['读书'],
        body: '第二条',
      ),
    );
    // 先读一次 visibleNotes 把缓存填上，验证改写标签后缓存会失效。
    expect(
      repository.visibleNotes.every((Note note) => note.tags.contains('读书')),
      isTrue,
    );
    repository.setActiveTag('读书');

    final removed = await repository.deleteTag('读书');

    expect(removed, 2);
    expect(
      repository.visibleNotes.every((Note note) => !note.tags.contains('读书')),
      isTrue,
      reason: '删标签后列表必须立刻反映，不能返回改写前的缓存',
    );
    expect(repository.tags, <String>['想法']);
    expect(repository.activeTag, isNull, reason: '删掉的标签不能还挂在筛选上');
    expect(repository.notes.map((Note note) => note.body).toList(), <String>[
      '第一条',
      '第二条',
    ]);
    expect(
      repository.notes.every((Note note) => note.updated == updated),
      isTrue,
      reason: '整理标签不该把笔记顶到列表最前面',
    );
  });

  testWidgets('主页标签弹层只做筛选，不再提供删除入口', (WidgetTester tester) async {
    final root = _tempRoot('xiaoji_tag_ui_');
    late NoteRepository repository;
    await tester.runAsync(() async {
      repository = NoteRepository(await NoteStore.openAt(root));
      await repository.upsert(
        Note(
          id: 'tagged',
          created: DateTime(2026, 11, 1, 8, 0),
          updated: DateTime(2026, 11, 1, 8, 0),
          tags: const <String>['读书'],
          body: '带标签的一条',
        ),
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomePage(repository: repository),
      ),
    );
    await _pumpFrames(tester, frames: 8);

    // 打开标签筛选弹层，点标签即筛选并收起。
    await tester.tap(find.byIcon(Icons.sell_outlined));
    await _pumpFrames(tester, frames: 8);
    // 列表卡片上也有一个 #读书 chip，弹层里的那个在树里更靠后。
    expect(find.text('#读书'), findsWidgets);

    await tester.tap(find.text('#读书').last);
    await _pumpFrames(tester, frames: 8);

    expect(repository.activeTag, '读书');
    expect(find.text('删除标签 #读书？'), findsNothing);
    expect(repository.tags, <String>['读书']);
  });

  testWidgets('超长粘贴文本的摘要按卡片总行数封顶', (WidgetTester tester) async {
    final String longLine =
        '这是一段从别处复制过来的很长正文，用来测试摘要总行数上限。' * 3;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          // 列表里高度是无界的，这里用滚动容器还原同样的约束。
          body: SingleChildScrollView(
            child: NoteTileComfortable(
              note: Note(
                id: 'long',
                created: DateTime(2026, 11, 1, 8, 0),
                updated: DateTime(2026, 11, 1, 8, 0),
                body: List<String>.filled(5, longLine).join('\n'),
              ),
              thumbnailPaths: const <String>[],
              onTap: () {},
              onLongPress: () {},
            ),
          ),
        ),
      ),
    );
    await _pumpFrames(tester, frames: 4);

    // 5 行摘要 ≈ 5 × 23px ≈ 116px；标题/时间/内边距合计约 100px。
    // 旧实现每块各自 maxLines，长行折行后能到 20 行左右（> 500px）。
    final double tileHeight =
        tester.getSize(find.byType(NoteTileComfortable)).height;
    expect(tileHeight, lessThan(300));
  });

  testWidgets('两张表格的预览行数共用同一份预算', (WidgetTester tester) async {
    const String table = '| 名称 | 数量 |\n| --- | --- |\n| 甲 | 1 |\n| 乙 | 2 |';
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: NoteTileComfortable(
              note: Note(
                id: 'two-tables',
                created: DateTime(2026, 11, 12, 8, 0),
                updated: DateTime(2026, 11, 12, 8, 0),
                body: '$table\n\n$table\n\n表格后面的正文不应该出现',
              ),
              thumbnailPaths: const <String>[],
              onTap: () {},
              onLongPress: () {},
            ),
          ),
        ),
      ),
    );
    await _pumpFrames(tester, frames: 4);

    // 每张表 3 行（表头 + 2 行数据），两张合计 6 行，超出 5 行预算：
    // 第一张完整显示，第二张只留 2 行，后面的正文不再出现。
    final List<Table> tables =
        tester.widgetList<Table>(find.byType(Table)).toList();
    expect(tables.length, 2);
    expect(tables[0].children.length, 3);
    expect(tables[1].children.length, 2);
    expect(find.text('表格后面的正文不应该出现'), findsNothing);
  });

  testWidgets('摘要含标签/待办/引用时不抛异常且高度有限', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: NoteTileComfortable(
              note: Note(
                id: 'mixed',
                created: DateTime(2026, 11, 6, 9, 0),
                updated: DateTime(2026, 11, 6, 9, 0),
                body: '# 标题\n#标签 #测试\n- [ ] 待办一条\n> 引用内容\n'
                    '普通正文一行，长度足够触发折行判断的内容。',
              ),
              thumbnailPaths: const <String>[],
              onTap: () {},
              onLongPress: () {},
            ),
          ),
        ),
      ),
    );
    await _pumpFrames(tester, frames: 4);

    // 标签胶囊、待办勾选框是 WidgetSpan：TextPainter 直接 layout 会抛异常，
    // release 下整张卡片变灰色错误块且高度无穷大（1.6.2 的线上问题）。
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(NoteTileComfortable)).height,
      lessThan(400),
    );
  });

  testWidgets('表格单元格超长时摘要卡片高度受控', (WidgetTester tester) async {
    // 单元格 3500 字符：旧实现单元格不限行，380 宽时单张表能撑到 29466px，
    // 列表「滚不到底」，下面的笔记永远滑不出来（用户反馈）。
    final String huge = '超长单元格内容' * 500;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: NoteTileComfortable(
              note: Note(
                id: 'huge-table',
                created: DateTime(2026, 11, 20, 8, 0),
                updated: DateTime(2026, 11, 20, 8, 0),
                body: '| 名称 | 备注 |\n| --- | --- |\n'
                    '| 苹果 | $huge |\n| 香蕉 | 短 |',
              ),
              thumbnailPaths: const <String>[],
              onTap: () {},
              onLongPress: () {},
            ),
          ),
        ),
      ),
    );
    await _pumpFrames(tester, frames: 4);

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(NoteTileComfortable)).height,
      lessThan(600),
    );
  });

  testWidgets('代码块超长单行时摘要卡片高度受控', (WidgetTester tester) async {
    // 压缩 JSON / base64 常见「一整行几千字符」：不限长时会在卡片里折成
    // 上百行，同样把列表卡住（用户反馈「滚不到底，中途停住」）。
    final String line = 'x' * 3000;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: NoteTileComfortable(
              note: Note(
                id: 'huge-code',
                created: DateTime(2026, 11, 20, 9, 0),
                updated: DateTime(2026, 11, 20, 9, 0),
                body: '```dart\n$line\n$line\n```\n\n代码后面的正文',
              ),
              thumbnailPaths: const <String>[],
              onTap: () {},
              onLongPress: () {},
            ),
          ),
        ),
      ),
    );
    await _pumpFrames(tester, frames: 4);

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(NoteTileComfortable)).height,
      lessThan(600),
    );
  });

  testWidgets('真机宽度下表格横向溢出时不再抛异常', (WidgetTester tester) async {
    // 回归：表格预览横向溢出时曾用 OverflowBox 撑开内容，列表卡片的父级
    // 高度约束是无限的，OverflowBox 把高度算成 Infinity 直接抛异常 ——
    // release 下整张卡片变空白且高度无穷大，列表滚到它就停住（真机 464
    // 宽必现；测试默认 800 宽表格不溢出，所以以前一直没测到）。
    await tester.binding.setSurfaceSize(const Size(464, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final String longCell = '很长的单元格内容' * 5;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: NoteTileComfortable(
              note: Note(
                id: 'wide-table',
                created: DateTime(2026, 11, 28, 13, 13),
                updated: DateTime(2026, 11, 28, 13, 13),
                body: '| 甲方 | 乙方 | 金额 | 日期 | 备注 | 状态 |\n'
                    '| --- | --- | --- | --- | --- | --- |\n'
                    '| $longCell | $longCell | $longCell | $longCell | '
                    '$longCell | $longCell |',
              ),
              thumbnailPaths: const <String>[],
              onTap: () {},
              onLongPress: () {},
            ),
          ),
        ),
      ),
    );
    await _pumpFrames(tester, frames: 4);

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(NoteTileComfortable)).height,
      lessThan(900),
    );
  });

  testWidgets('标签管理页点「…」可以删除标签', (WidgetTester tester) async {
    final root = _tempRoot('xiaoji_tag_manage_');
    late NoteRepository repository;
    await tester.runAsync(() async {
      repository = NoteRepository(await NoteStore.openAt(root));
      await repository.upsert(
        Note(
          id: 'tagged',
          created: DateTime(2026, 11, 1, 8, 0),
          updated: DateTime(2026, 11, 1, 8, 0),
          tags: const <String>['读书'],
          body: '带标签的一条',
        ),
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: TagsPage(repository: repository),
      ),
    );
    await _pumpFrames(tester, frames: 8);
    expect(find.text('#读书'), findsOneWidget);

    // 行尾「…」→ 删除标签 → 二次确认。
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await _pumpFrames(tester, frames: 8);
    await tester.tap(find.text('删除标签'));
    await _pumpFrames(tester, frames: 8);
    expect(find.text('删除标签「读书」？'), findsOneWidget);

    await tester.tap(find.text('删除标签'));
    // 删除要真实落盘（saveNote 是真实文件 I/O）：交替「让出真实时间」与
    // 「pump 冲刷微任务」，await 链才能一步步推进。
    // 等到标签真的删掉为止（最多约 5 秒）：机器繁忙时固定等 240ms 会偶发超时。
    for (var i = 0; i < 50 && repository.tags.isNotEmpty; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await _pumpFrames(tester, frames: 2);
    }

    expect(repository.tags, isEmpty);

    // 删除成功会出 4 秒提示条：把计时器走完，避免测试结束仍挂着 Timer。
    await tester.pump(const Duration(seconds: 5));
    await _pumpFrames(tester, frames: 4);
  });

  testWidgets('图片查看器的视口是整屏，双击放大后仍铺满屏幕', (WidgetTester tester) async {
    final tempDir = Directory.systemTemp.createTempSync('xiaoji_viewer_');
    addTearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });
    // 1x1 透明 PNG：测试只关心布局，不关心像素内容。
    final File image = File('${tempDir.path}/a.png')
      ..writeAsBytesSync(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
        'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
      ));
    final ValueNotifier<Offset> dragOffset = ValueNotifier<Offset>(Offset.zero);
    addTearDown(dragOffset.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: ImageViewerPage(
          absolutePath: image.path,
          dragOffset: dragOffset,
        ),
      ),
    );
    await _pumpFrames(tester, frames: 6);

    // 视口必须是整屏：之前 InteractiveViewer 只有图片那么大，
    // 双击放大后图片会被这块小视口裁掉一部分（用户实测）。
    final Size view = tester.view.physicalSize / tester.view.devicePixelRatio;
    final Size viewerSize = tester.getSize(find.byType(InteractiveViewer));
    expect(viewerSize.width, closeTo(view.width, 0.5));
    expect(viewerSize.height, closeTo(view.height, 0.5));

    // 双击中心放大到 2.5 倍。
    final Offset center = tester.getCenter(find.byType(InteractiveViewer));
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(center);
    await _pumpFrames(tester, frames: 8);

    final TransformationController transform = tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!;
    expect(transform.value.getMaxScaleOnAxis(), closeTo(2.5, 0.05));
  });

  // 用户反馈：图片查看没放大时只能上下拖。微信是「图随手走」——任意方向
  // 拖动图片都跟手，并按离原点的距离等比缩小。
  testWidgets('图片查看器 1x 时任意方向拖动都跟手', (WidgetTester tester) async {
    final tempDir = Directory.systemTemp.createTempSync('xiaoji_viewer_');
    addTearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });
    final File image = File('${tempDir.path}/a.png')
      ..writeAsBytesSync(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
        'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
      ));
    final ValueNotifier<Offset> dragOffset = ValueNotifier<Offset>(Offset.zero);
    addTearDown(dragOffset.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: ImageViewerPage(
          absolutePath: image.path,
          dragOffset: dragOffset,
        ),
      ),
    );
    await _pumpFrames(tester, frames: 6);

    // 竖直拖动：跟手（小于关闭阈值，松手回弹）。
    final Offset center = tester.getCenter(find.byType(InteractiveViewer));
    final TestGesture vertical = await tester.startGesture(center);
    await vertical.moveBy(const Offset(0, 90));
    await tester.pump();
    expect(dragOffset.value.dy, closeTo(90, 2));
    await vertical.up();
    await _pumpFrames(tester, frames: 8); // 回弹

    // 横向拖动：同样跟手，且不触发关闭。
    final TestGesture horizontal = await tester.startGesture(center);
    await horizontal.moveBy(const Offset(90, 0));
    await tester.pump();
    expect(dragOffset.value.dx, closeTo(90, 2));
    expect(dragOffset.value.dy, closeTo(0, 2));
    await horizontal.up();
    // 双击识别器的计时器要走完，否则测试收尾会报 pending timer。
    await tester.pump(const Duration(milliseconds: 400));
  });

  // 用户反馈：单击开关顶栏。微信里单击是隐藏/显示顶栏。
  testWidgets('图片查看器单击切换顶栏', (WidgetTester tester) async {
    final tempDir = Directory.systemTemp.createTempSync('xiaoji_viewer_');
    addTearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });
    final File image = File('${tempDir.path}/a.png')
      ..writeAsBytesSync(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
        'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
      ));
    final ValueNotifier<Offset> dragOffset = ValueNotifier<Offset>(Offset.zero);
    addTearDown(dragOffset.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: ImageViewerPage(
          absolutePath: image.path,
          dragOffset: dragOffset,
        ),
      ),
    );
    await _pumpFrames(tester, frames: 6);

    // 只取顶栏那一层淡入淡出：关闭按钮内部也有 AppPressable 的 AnimatedOpacity。
    final Finder topBarFade = find.ancestor(
      of: find.byTooltip('关闭'),
      matching: find.byType(AnimatedOpacity),
    );
    expect(
      tester.widget<AnimatedOpacity>(topBarFade).opacity,
      1,
    );

    await tester.tapAt(tester.getCenter(find.byType(InteractiveViewer)));
    // 单击要等双击计时窗口结束才成立。
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      tester.widget<AnimatedOpacity>(topBarFade).opacity,
      0,
    );
  });
}
