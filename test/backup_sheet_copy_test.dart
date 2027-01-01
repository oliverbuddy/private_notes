import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/data/backup_service.dart';
import 'package:xiaoji/settings/backup_sheets.dart';
import 'package:xiaoji/theme/app_theme.dart';

/// 备份/恢复弹层的文案与信息是否一目了然。
///
/// 用户反馈文案绕、看不出关键信息，这里把「用户能读到什么」锁住：
/// 每个动作一句话说清结果，备份列表带体积，恢复弹层给总占用。
void main() {
  testWidgets('导出选项在一个弹层里同时选择锁定笔记与加密', (
    WidgetTester tester,
  ) async {
    BackupExportOptions? picked;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Builder(
        builder: (BuildContext context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              picked = await showBackupExportOptionsSheet(context, lockedCount: 2);
            },
            child: const Text('打开导出选项'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开导出选项'));
    await tester.pumpAndSettle();

    expect(find.text('导出到文件'), findsOneWidget);
    expect(find.text('不含锁定笔记（默认）'), findsOneWidget);
    expect(find.text('含锁定笔记（明文）'), findsOneWidget);
    expect(find.text('明文 zip'), findsOneWidget);
    expect(find.text('口令加密'), findsOneWidget);
    expect(find.text('继续'), findsOneWidget);

    await tester.tap(find.text('含锁定笔记（明文）'));
    await tester.tap(find.text('口令加密'));
    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();
    expect(picked?.includeLocked, isTrue);
    expect(picked?.encrypt, isTrue);
  });

  testWidgets('小屏输入备份口令时，键盘上方可滚动到确认按钮', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Builder(builder: (context) => Scaffold(
        body: TextButton(
          onPressed: () => showBackupPasswordSheet(context, creating: true),
          child: const Text('设置'),
        ),
      )),
    ));
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('确定'));
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.text('确定')).dy, lessThanOrEqualTo(248));
  });

  testWidgets('恢复弹层：每份备份显示体积，顶部给出总占用', (
    WidgetTester tester,
  ) async {
    final Directory dir = Directory.systemTemp.createTempSync('xiaoji_sheet_');
    addTearDown(() {
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    });
    final List<BackupEntry> backups = <BackupEntry>[
      BackupEntry(
        file: File('${dir.path}/auto-1.zip'),
        time: DateTime(2026, 12, 12, 8),
        kind: BackupKind.auto,
        size: 3 * 1024 * 1024,
      ),
      BackupEntry(
        file: File('${dir.path}/manual-1.zip'),
        time: DateTime(2026, 12, 11, 20),
        kind: BackupKind.manual,
        size: 1024 * 1024,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () =>
                    showRestoreSourceMenu(context, backups: backups),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(find.text('自动备份 · 3.0 MB'), findsOneWidget);
    expect(find.text('手动备份 · 1.0 MB'), findsOneWidget);
    // 2 份合计 4 MB，用户能一眼看出备份占了多少存储。
    expect(find.textContaining('应用内 2 份 · 共 4.0 MB'), findsOneWidget);
    expect(find.textContaining('整库替换为备份里的笔记与附件'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('点恢复条目返回该文件路径', (
    WidgetTester tester,
  ) async {
    final Directory dir = Directory.systemTemp.createTempSync('xiaoji_pick_');
    addTearDown(() {
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    });
    final String target = '${dir.path}/auto-9.zip';
    String? picked;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  picked = await showRestoreSourceMenu(
                    context,
                    backups: <BackupEntry>[
                      BackupEntry(
                        file: File(target),
                        time: DateTime(2026, 12, 12, 8),
                        kind: BackupKind.auto,
                        size: 2048,
                      ),
                    ],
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
    await tester.tap(find.text('自动备份 · 2 KB'));
    await tester.pumpAndSettle();
    expect(picked, target);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
