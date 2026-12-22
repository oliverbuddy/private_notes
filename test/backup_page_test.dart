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
  testWidgets('备份页展示主操作、自动备份和合并后的数据说明', (
    WidgetTester tester,
  ) async {
    final Directory temp = Directory.systemTemp.createTempSync('xiaoji_backup_page_');
    addTearDown(() => temp.deleteSync(recursive: true));
    late NoteRepository repository;
    await tester.runAsync(() async {
      final store = await NoteStore.openAt(Directory(p.join(temp.path, 'Xiaoji')));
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
    expect(find.text('数据说明'), findsOneWidget);
    expect(find.textContaining('存放位置：'), findsOneWidget);
    expect(find.textContaining('保留策略：'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
