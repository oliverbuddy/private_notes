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
  testWidgets('备份弹层：动作一句话说清，备份可看到预计体积', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showBackupMenu(
                  context,
                  autoEnabled: false,
                  autoBusy: false,
                  encrypted: false,
                  autoStatusLabel: '',
                  folderLabel: '未选择',
                  lastBackupLabel: '上次备份：今天 08:00',
                  backupBytes: Future<int>.value(12 * 1024 * 1024),
                  lockedCount: 2,
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    // 关闭自动备份时，直接说「数据仍然在哪、留几份」，不解释实现。
    expect(find.text('每天自动备份到应用内（保留 2 份）'), findsOneWidget);
    expect(find.text('立即备份'), findsOneWidget);
    expect(find.text('存到应用内 · 预计 12.0 MB'), findsOneWidget);
    expect(find.text('导出 zip 文件…'), findsOneWidget);
    expect(find.text('从备份恢复'), findsOneWidget);
    expect(find.text('选一份备份或 zip，整体恢复到备份时'), findsOneWidget);
    expect(find.text('导入 Markdown 文件…'), findsOneWidget);
    // 有锁定笔记时必须说清外置备份/默认导出不含它们，不能静默漏掉。
    expect(
      find.textContaining('有 2 篇锁定笔记：外置自动备份与默认导出不含它们'),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox.shrink());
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

  testWidgets('点「立即备份」返回对应动作，点恢复条目返回该文件路径', (
    WidgetTester tester,
  ) async {
    BackupAction? action;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  action = await showBackupMenu(
                    context,
                    autoEnabled: true,
                    autoBusy: false,
                    encrypted: false,
                    autoStatusLabel: '',
                    folderLabel: '下载/Xiaoji',
                    lastBackupLabel: '上次备份：今天 08:00',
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
    // 开启自动备份时，副标题只说文件夹，不再堆状态。
    expect(find.text('当前文件夹：下载/Xiaoji'), findsOneWidget);
    expect(find.text('加密备份包'), findsOneWidget);

    await tester.tap(find.text('立即备份'));
    await tester.pumpAndSettle();
    expect(action, BackupAction.backupNow);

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
