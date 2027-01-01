import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xiaoji/data/note_repository.dart';
import 'package:xiaoji/data/note_store.dart';
import 'package:xiaoji/models/note.dart';
import 'package:xiaoji/settings/backup_page.dart';
import 'package:xiaoji/theme/app_theme.dart';

void main() {
  testWidgets('备份和恢复相邻，换机独立分组，自动备份按需管理', (
    WidgetTester tester,
  ) async {
    final Directory temp =
        Directory.systemTemp.createTempSync('xiaoji_backup_page_');
    addTearDown(() => temp.deleteSync(recursive: true));
    late NoteRepository repository;
    await tester.runAsync(() async {
      final store =
          await NoteStore.openAt(Directory(p.join(temp.path, 'Xiaoji')));
      repository = NoteRepository(store);
      await repository.load();
      await repository.upsert(Note(
        id: 'n1',
        created: DateTime(2026, 12, 22),
        updated: DateTime(2026, 12, 22),
        body: '正文',
      ));
    });

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: BackupPage(repository: repository),
    ));
    await tester.pumpAndSettle();

    expect(find.text('备份与恢复'), findsOneWidget);
    expect(find.text('立即备份'), findsOneWidget);
    expect(find.text('自动备份到文件夹'), findsOneWidget);
    expect(find.text('从备份恢复'), findsOneWidget);
    expect(find.text('导出到文件'), findsOneWidget);
    expect(find.text('导入 Markdown'), findsOneWidget);
    expect(find.text('应用内备份'), findsOneWidget);
    expect(find.text('换机与导入'), findsOneWidget);
    expect(find.textContaining('卸载'), findsOneWidget);
    expect(tester.getTopLeft(find.text('从备份恢复')).dy,
        lessThan(tester.getTopLeft(find.text('自动备份到文件夹')).dy));

    await tester.runAsync(() => repository.updateSettings(repository.settings
        .copyWith(externalBackupUri: 'content://tree/primary%3ANotes')));
    await tester.pumpAndSettle();
    expect(find.text('更换文件夹'), findsNothing);
    await tester.tap(find.text('自动备份到文件夹'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(repository.backupBusy, isTrue);
    var started = false;
    await repository.runBackupAction(() async => started = true);
    expect(started, isFalse);
    expect(find.text('更换文件夹'), findsOneWidget);
    expect(find.text('关闭自动备份'), findsOneWidget);
    expect(repository.settings.externalBackupUri, isNotNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(repository.backupBusy, isFalse);
    expect(repository.settings.externalBackupUri, isNotNull);
    expect(tester.takeException(), isNull);
  });
}
