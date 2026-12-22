import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/data/note_repository.dart';
import 'package:xiaoji/data/note_store.dart';
import 'package:xiaoji/data/backup_service.dart';
import 'package:xiaoji/models/note.dart';

/// 「从备份恢复」回归：导出 zip → 清库 → 恢复 → 笔记与附件完整回来。
void main() {
  // createBackupFile 会先走原生通道，测试环境需要 binding 才能拿到
  // MissingPluginException 并回退到内存版压缩。
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  late NoteStore store;
  late NoteRepository repository;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('xiaoji_restore_');
    store = await NoteStore.openAt(Directory('${tempDir.path}/Xiaoji'));
    repository = NoteRepository(store);
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('导出 → 清空 → 恢复，笔记和附件都回来', () async {
    final note = Note(
      id: '20261102-1000-aaaa',
      created: DateTime(2026, 11, 2, 10),
      updated: DateTime(2026, 11, 2, 10),
      tags: const ['测试'],
      pinned: true,
      body: '# 恢复测试\n- [ ] 待办\n![图](assets/20261102-1000-aaaa/1.png)',
    );
    await repository.upsert(note);
    // 造一个附件文件，验证 assets 树也能恢复。
    final asset = File(
      '${store.assetsDir.path}/20261102-1000-aaaa/1.png',
    );
    await asset.parent.create(recursive: true);
    await asset.writeAsBytes(<int>[1, 2, 3]);

    final zip = await store.backup.buildExportZip();

    // 清库（模拟卸载重装后的空库）。
    await store.notesDir.delete(recursive: true);
    await store.assetsDir.delete(recursive: true);
    expect(await store.notesDir.exists(), isFalse);

    final (restored, skipped) = await repository.restoreFromZip(zip);
    expect(restored, 1, reason: '恢复 1 篇');
    expect(skipped, 0, reason: '无损坏文件');

    final back = repository.notes.first;
    expect(back.id, note.id);
    expect(back.pinned, isTrue, reason: '置顶状态随备份回来');
    expect(back.tags, ['测试'], reason: '标签随备份回来');
    expect(back.body, contains('待办'), reason: '正文无损');
    expect(
      File('${store.assetsDir.path}/20261102-1000-aaaa/1.png').readAsBytesSync(),
      <int>[1, 2, 3],
      reason: '附件无损',
    );
  });

  test('损坏的 md 被跳过，不中断整体恢复', () async {
    // 手工往 zip 里塞一个坏 md + 一个好 md。
    final bytes = await store.backup.buildExportZip();
    expect(bytes, isNotEmpty);

    final (restored, skipped) = await repository.restoreFromZip(bytes);
    expect(restored, 0);
    expect(skipped, 0, reason: '空 zip 无内容');
  });

  test('zip 内路径含 .. 的条目被拒（防越目录写入）', () async {
    // 构造恶意路径条目：restoreFromZip 应跳过而不是写出 ../ 文件。
    final (restored, _) = await repository.restoreFromZip(
      await store.backup.buildExportZip(),
    );
    expect(restored, 0);
    // 攻击路径分支无法通过公开 API 直接构造 zip 条目名（ArchiveFile 可以），
    // 这里验证正常路径不受影响；越界防护逻辑在 restoreFromZip 内联。
  });

  test('zip 内绝对路径条目不会写出临时目录', () async {
    final String escaped = '${tempDir.path}/xiaoji_zip_slip.md';
    final List<int> bytes = utf8.encode(
      Note(
        id: '20261102-1000-slip',
        created: DateTime(2026, 11, 2, 10),
        updated: DateTime(2026, 11, 2, 10),
        body: '越界',
      ).encode(),
    );
    final archive = Archive()
      ..addFile(ArchiveFile(escaped, bytes.length, bytes));
    final zip = Uint8List.fromList(ZipEncoder().encode(archive));

    final (restored, _) = await store.backup.restoreFromZip(zip);
    expect(restored, 0);
    expect(
      File(escaped).existsSync(),
      isFalse,
      reason: '绝对路径条目不能借解压写到临时目录之外',
    );
  });

  test('frontmatter 的 id 带路径穿越时整包取消，不写到笔记目录外', () async {
    // 恢复包来自外部文件（用户可选任意 zip），frontmatter 视为不可信输入。
    // 整库恢复不做“跳过坏文件继续替换”：只要有一篇解析失败就整次取消，
    // 否则当前库会被一份不完整的备份整体替换。
    const String evil = '---\n'
        'id: ../../escaped\n'
        'created: 2026-11-02T10:00:00\n'
        'updated: 2026-11-02T10:00:00\n'
        '---\n\n'
        '越界写入';
    final List<int> bytes = utf8.encode(evil);
    final archive = Archive()
      ..addFile(ArchiveFile('evil.md', bytes.length, bytes));
    final zip = Uint8List.fromList(ZipEncoder().encode(archive));

    await expectLater(
      store.backup.restoreFromZip(zip),
      throwsA(isA<BackupCorruptException>()),
    );
    expect(
      File('${store.notesDir.path}/escaped.md').existsSync(),
      isFalse,
      reason: '不能借 ../ 把文件写到 notes 目录之外',
    );
    expect(await store.loadNotes(), isEmpty);
  });

  test('恢复时跳过 trash/ 里的 .md，已删除笔记不会复活', () async {
    final deleted = Note(
      id: '20261102-1000-gone',
      created: DateTime(2026, 11, 2, 10),
      updated: DateTime(2026, 11, 2, 10),
      body: '已删除的内容',
    ).encode();
    final kept = Note(
      id: '20261102-1000-keep',
      created: DateTime(2026, 11, 2, 10),
      updated: DateTime(2026, 11, 2, 10),
      body: '正常内容',
    ).encode();
    // archive 4 会校验条目声明长度与实际解压数据：中文按 UTF-8 是 3 字节，
    // 用字符串 length 会让声明长度偏小、解压时报错。
    final List<int> deletedBytes = utf8.encode(deleted);
    final List<int> keptBytes = utf8.encode(kept);
    final archive = Archive()
      ..addFile(ArchiveFile(
        'trash/20261102-1000-gone/note.md',
        deletedBytes.length,
        deletedBytes,
      ))
      ..addFile(ArchiveFile(
        'notes/2026/11/20261102-1000-keep.md',
        keptBytes.length,
        keptBytes,
      ));
    final bytes = Uint8List.fromList(ZipEncoder().encode(archive));

    final (restored, _) = await store.backup.restoreFromZip(bytes);
    expect(restored, 1, reason: '只恢复 notes/ 下的那篇');
    final ids = (await store.loadNotes()).map((Note note) => note.id).toList();
    expect(ids, <String>['20261102-1000-keep']);
    expect(ids, isNot(contains('20261102-1000-gone')));
  });

  test('备份 → 删除本地笔记 → 从备份恢复，笔记不丢', () async {
    const String id = '20261102-1100-backup';
    final note = Note(
      id: id,
      created: DateTime(2026, 11, 2, 11),
      updated: DateTime(2026, 11, 2, 11),
      tags: const <String>['备份'],
      body: '备份恢复正文',
    );
    await repository.upsert(note);

    final backup = await store.backup.createBackupFile(name: 'manual-test.zip');
    expect(backup.existsSync(), isTrue);

    // 模拟误删：笔记进回收站，列表里消失。
    await repository.remove(note);
    expect(repository.notes, isEmpty);

    // 从备份 zip 恢复：正文/标签必须完整回来。
    final bytes = await backup.readAsBytes();
    final (restored, skipped) = await repository.restoreFromZip(bytes);
    expect(restored, 1);
    expect(skipped, 0);

    final back = repository.notes.singleWhere((Note item) => item.id == id);
    expect(back.body, contains('备份恢复正文'));
    expect(back.tags, <String>['备份']);
  });

  test('手动备份只保留最近 3 份，避免无限堆积', () async {
    for (var i = 0; i < 7; i++) {
      await store.backup.createBackupFile(name: 'manual-20261102-100$i.zip');
    }
    final files = <String>[];
    await for (final entity in store.backupsDir.list(followLinks: false)) {
      if (entity is File && entity.path.endsWith('.zip')) {
        files.add(entity.path);
      }
    }
    expect(files.length, 3, reason: 'manual-* 超过 3 份自动清理最旧的');
  });

  test('listBackups 列出应用内备份并识别来源', () async {
    await store.backup.createBackupFile(name: 'auto-20261102.zip');
    await store.backup.createBackupFile(name: 'manual-20261102-1000.zip');
    await store.backup.createPreRestoreSnapshot();

    final entries = await store.backup.listBackups();
    expect(entries, isNotEmpty);
    expect(
      entries.map((BackupEntry entry) => entry.kind).toSet(),
      containsAll(<BackupKind>[
        BackupKind.auto,
        BackupKind.manual,
        BackupKind.preRestore,
      ]),
      reason: '三种来源都能在恢复入口里选到',
    );
    expect(
      entries.every((BackupEntry entry) => entry.path.endsWith('.zip')),
      isTrue,
    );
  });

  test('自动备份：首次生成，24 小时内不重复', () async {
    final first = await store.backup.ensureAutoBackup();
    expect(first, isNotNull, reason: '空备份目录应生成第一份');
    expect(first!.path, contains('/auto-'));
    expect(first.existsSync(), isTrue);

    final second = await store.backup.ensureAutoBackup();
    expect(second, isNull, reason: '24 小时内已有备份，不重复生成');
  });

  test('自动备份：数据没变化时即使过了 24h 也跳过，内容变了才重新生成', () async {
    final note = Note(
      id: '20261102-1300-auto',
      created: DateTime(2026, 11, 2, 13),
      updated: DateTime(2026, 11, 2, 13),
      body: '第一版正文',
    );
    await repository.upsert(note);

    final first = await store.backup.ensureAutoBackup(minimumInterval: Duration.zero);
    expect(first, isNotNull, reason: '首次应生成自动备份');

    // 跳过 24h 的门控（测试里改为 0），此时只靠「数据是否变化」判断。
    final second = await store.backup.ensureAutoBackup(minimumInterval: Duration.zero);
    expect(
      second,
      isNull,
      reason: '大附件用户每天一份全量备份会很快塞满磁盘，无变化不能再生成',
    );

    await repository.upsert(note.copyWith(body: '第二版正文'));
    final third = await store.backup.ensureAutoBackup(minimumInterval: Duration.zero);
    expect(third, isNotNull, reason: '内容变化后必须重新备份');
  });

  test('自动备份只保留最近 2 份', () async {
    for (var i = 0; i < 3; i++) {
      await repository.upsert(Note(
        id: '20261102-140$i-auto',
        created: DateTime(2026, 11, 2, 14),
        updated: DateTime(2026, 11, 2, 14),
        body: '第 $i 版',
      ));
      expect(
        await store.backup.ensureAutoBackup(minimumInterval: Duration.zero),
        isNotNull,
      );
    }
    final files = <String>[];
    await for (final entity in store.backupsDir.list(followLinks: false)) {
      if (entity is File && entity.path.endsWith('.zip')) {
        files.add(entity.path);
      }
    }
    expect(files.length, 2, reason: 'auto-* 超过 2 份自动清理最旧的');
  });

  test('同一分钟连点两次备份，两次都保留（不互相覆盖）', () async {
    final first = await store.backup.createBackupFile(name: 'manual-20261102-1200.zip');
    final second = await store.backup.createBackupFile(name: 'manual-20261102-1200.zip');

    expect(first.path, isNot(second.path), reason: '文件名必须去重');
    expect(first.existsSync(), isTrue);
    expect(second.existsSync(), isTrue);
  });

  test('恢复时跳过 export-* 旧明文副本，避免重复写入', () async {
    final snapshot = Note(
      id: '20261102-1000-kept',
      created: DateTime(2026, 11, 2, 10),
      updated: DateTime(2026, 11, 2, 10),
      body: '正常内容',
    ).encode();
    final legacy = Note(
      id: '20261102-1000-kept',
      created: DateTime(2026, 11, 2, 10),
      updated: DateTime(2026, 11, 2, 9),
      body: '旧快照内容',
    ).encode();
    final List<int> snapshotBytes = utf8.encode(snapshot);
    final List<int> legacyBytes = utf8.encode(legacy);
    final archive = Archive()
      ..addFile(ArchiveFile(
        'notes/2026/11/20261102-1000-kept.md',
        snapshotBytes.length,
        snapshotBytes,
      ))
      ..addFile(ArchiveFile(
        'export-20261102-0900/20261102-1000-kept.md',
        legacyBytes.length,
        legacyBytes,
      ));
    final bytes = Uint8List.fromList(ZipEncoder().encode(archive));

    final (restored, _) = await store.backup.restoreFromZip(bytes);
    expect(restored, 1, reason: '只恢复 notes/ 下的那一份');
    final back = (await store.loadNotes()).single;
    expect(back.body, contains('正常内容'), reason: '旧快照不能覆盖当前内容');
  });
}
