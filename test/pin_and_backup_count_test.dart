import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/data/note_repository.dart';
import 'package:xiaoji/data/note_store.dart';
import 'package:xiaoji/data/backup_service.dart';
import 'package:xiaoji/models/note.dart';

/// 回归用例：
/// - 置顶 / 取消置顶只改 frontmatter 的 pinned，不动正文、不产生回收站条目；
/// - 备份摘要的「笔记数」与恢复口径一致：旧包里的 trash / versions 目录
///   恢复时会被跳过，摘要里也不能算成待恢复的笔记。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  late NoteStore store;
  late NoteRepository repository;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('xiaoji_pin_backup_');
    store = await NoteStore.openAt(Directory('${tempDir.path}/Xiaoji'));
    repository = NoteRepository(store);
    await repository.load();
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('取消置顶不删笔记、不改正文、不进回收站', () async {
    final DateTime t = DateTime(2026, 11, 20, 10);
    await repository.upsert(Note(id: 'a', created: t, updated: t, body: '正文 A'));
    await repository.upsert(
      Note(id: 'b', created: t, updated: t, pinned: true, body: '正文 B'),
    );

    await repository.togglePin(
      repository.notes.firstWhere((Note n) => n.id == 'b'),
    );

    expect(repository.notes.length, 2);
    expect(
      repository.notes.firstWhere((Note n) => n.id == 'b').body,
      '正文 B',
    );
    expect(
      repository.visibleNotes.map((Note n) => n.id),
      containsAll(<String>['a', 'b']),
      reason: '取消置顶只是排到后面，不能从列表里消失',
    );
    expect(await store.listTrash(), isEmpty);

    // 再置顶、再取消置顶，数据仍然完好。
    await repository.togglePin(
      repository.notes.firstWhere((Note n) => n.id == 'b'),
    );
    await repository.togglePin(
      repository.notes.firstWhere((Note n) => n.id == 'b'),
    );
    expect(repository.notes.length, 2);
    expect(
      repository.notes.firstWhere((Note n) => n.id == 'b').body,
      '正文 B',
    );
    expect(await store.listTrash(), isEmpty);
    expect(
      File(store.pathFor(Note(id: 'b', created: t, updated: t, body: '')))
          .existsSync(),
      isTrue,
    );
  });

  test('旧版备份：摘要笔记数与实际恢复数一致', () async {
    final Archive archive = Archive();
    void add(String name, String body) {
      final List<int> bytes = utf8.encode(body);
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    }

    for (var i = 0; i < 8; i++) {
      add(
        'notes/2026/11/note$i.md',
        '---\nid: note$i\ncreated: 2026-11-01T10:00:00.000\n'
            'updated: 2026-11-01T10:00:00.000\n---\n正文 $i',
      );
    }
    // 旧包会把回收站与历史版本一起打包，恢复时这两类会被跳过。
    for (var i = 0; i < 6; i++) {
      add(
        'trash/t$i/note.md',
        '---\nid: t$i\ncreated: 2026-11-01T10:00:00.000\n'
            'updated: 2026-11-01T10:00:00.000\n---\n已删除 $i',
      );
    }
    for (var i = 0; i < 8; i++) {
      add(
        'versions/v$i/20261101-100000-000.md',
        '---\nid: v$i\ncreated: 2026-11-01T10:00:00.000\n'
            'updated: 2026-11-01T10:00:00.000\n---\n旧版本 $i',
      );
    }

    final List<int> encoded = ZipEncoder().encode(archive);
    final File zip = File('${tempDir.path}/legacy.zip');
    await zip.writeAsBytes(encoded);

    final BackupSummary summary = await store.backup.inspectBackupFile(zip.path);
    final (int restored, int skipped) =
        await repository.restoreFromZip(await zip.readAsBytes());

    expect(summary.noteCount, restored, reason: '摘要口径必须与恢复一致');
    expect(restored, 8);
    expect(skipped, 0, reason: 'trash/versions 是主动跳过，不算损坏文件');
  });

  test('恢复备份后清空标签筛选与搜索词，避免只看到部分笔记', () async {
    final Archive archive = Archive();
    final List<int> bytes = utf8.encode(
      '---\nid: note0\ncreated: 2026-11-01T10:00:00.000\n'
      'updated: 2026-11-01T10:00:00.000\n---\n恢复的正文',
    );
    archive.addFile(ArchiveFile('notes/2026/11/note0.md', bytes.length, bytes));
    final File zip = File('${tempDir.path}/one.zip');
    await zip.writeAsBytes(ZipEncoder().encode(archive));

    repository
      ..setActiveTag('读书')
      ..setQuery('恢复');
    await repository.restoreFromZip(await zip.readAsBytes());

    expect(repository.activeTag, isNull);
    expect(repository.query, isEmpty);
    expect(repository.visibleNotes.map((Note n) => n.id), <String>['note0']);
  });
}
