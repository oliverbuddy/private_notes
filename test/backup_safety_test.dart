import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xiaoji/data/backup_service.dart';
import 'package:xiaoji/data/note_repository.dart';
import 'package:xiaoji/data/note_store.dart';
import 'package:xiaoji/models/note.dart';
import 'package:xiaoji/models/note_settings.dart';

/// 备份/恢复安全性回归：
///  - 低空间生成恢复前快照时不能轮换掉旧备份；
///  - 恢复是整库快照，恢复前快照能完整回滚；
///  - 任何校验/暂存失败都不改动现有数据；
///  - 恢复在目录切换中途被杀时，下次启动能自动回滚；
///  - 自动备份的「数据没变跳过」不受 settings.json 影响。
Note _note(String id, {String body = '正文'}) => Note(
      id: id,
      created: DateTime(2026, 11, 10, 10),
      updated: DateTime(2026, 11, 10, 10),
      body: body,
    );

Uint8List _zip(Map<String, List<int>> entries) {
  final Archive archive = Archive();
  for (final MapEntry<String, List<int>> entry in entries.entries) {
    archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel channel = MethodChannel('xiaoji/native');
  late Directory tempDir;
  late NoteStore store;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('xiaoji_safety_');
    store = await NoteStore.openAt(Directory(p.join(tempDir.path, 'Xiaoji')));
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('低空间生成恢复前快照：不轮换旧备份，抛空间不足', () async {
    int free = 1 << 40;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'freeBytes') {
        return free;
      }
      throw MissingPluginException();
    });
    await store.saveNote(_note('a', body: '当前数据'));
    final File a = await store.backup
        .createBackupFile(name: 'manual-20260101-0000.zip');
    final File b = await store.backup
        .createBackupFile(name: 'manual-20260102-0000.zip');
    final File c = await store.backup
        .createBackupFile(name: 'manual-20260103-0000.zip');

    free = 1;
    await expectLater(
      store.backup.createPreRestoreSnapshot(),
      throwsA(
        isA<BackupSpaceException>().having(
          (BackupSpaceException e) => e.message,
          'message',
          contains('未生成恢复前快照'),
        ),
      ),
    );
    // 用户选中要恢复的那份旧备份必须还在，另外两份也不能被顺手删掉。
    expect(await a.exists(), isTrue);
    expect(await b.exists(), isTrue);
    expect(await c.exists(), isTrue);
  });

  test('整库快照恢复 + 恢复前快照完整回滚', () async {
    await store.saveNote(_note('a', body: '当前版本 A2'));
    await store.saveNote(_note('b', body: '当前新增 B'));
    final File snapshot = await store.backup.createPreRestoreSnapshot();

    final Uint8List backup = _zip(<String, List<int>>{
      'notes/2026/11/a.md': utf8.encode(_note('a', body: '备份版本 A1').encode()),
      'notes/2026/11/c.md': utf8.encode(_note('c', body: '备份里的 C').encode()),
    });
    final (int restored, int skipped) =
        await store.backup.restoreFromZip(backup);
    expect(restored, 2);
    expect(skipped, 0);
    Future<Map<String, String>> readBodies() async => <String, String>{
          for (final Note n in await store.loadNotes()) n.id: n.body,
        };
    expect(await readBodies(), <String, String>{
      'a': '备份版本 A1',
      'c': '备份里的 C',
    });

    // 用恢复前快照回滚：A 回 A2、B 回来、备份里的 C 消失。
    final (int rolledBack, _) =
        await store.backup.restoreFromZip(await snapshot.readAsBytes());
    expect(rolledBack, 2);
    expect(await readBodies(), <String, String>{
      'a': '当前版本 A2',
      'b': '当前新增 B',
    });
  });

  test('损坏备份整次取消：现有笔记与附件保持原样', () async {
    await store.saveNote(_note('keep', body: '现有内容'));
    final Directory assets = store.assetDirectoryOf('keep');
    await assets.create(recursive: true);
    final File image = File(p.join(assets.path, '1.png'));
    await image.writeAsBytes(<int>[7, 7]);

    final Uint8List backup = _zip(<String, List<int>>{
      'notes/2026/11/keep.md': utf8.encode(_note('keep', body: '新内容').encode()),
      'notes/2026/11/broken.md': utf8.encode('没有 frontmatter 的坏文件'),
      'assets/keep/1.png': <int>[9],
    });
    await expectLater(
      store.backup.restoreFromZip(backup),
      throwsA(isA<BackupCorruptException>()),
    );
    final Note loaded = (await store.loadNotes()).single;
    expect(loaded.body, '现有内容');
    expect(await image.readAsBytes(), <int>[7, 7]);
  });

  test('恢复前校验：选中最早的恢复前快照，先读取再轮换，并能回滚', () async {
    for (var i = 0; i < BackupPolicy.preRestoreKeep; i++) {
      await store.saveNote(_note('a', body: '快照$i'));
      final file = await store.backup.createPreRestoreSnapshot();
      await file.setLastModified(DateTime(2026, 1, i + 1));
    }
    final oldest = (await store.backup.listBackups()).last;
    await store.saveNote(_note('a', body: '当前稿'));
    final repo = NoteRepository(store);
    await repo.load();
    await repo.restoreFromZipFile(oldest.path);
    expect(repo.notes.single.body, '快照0');
    final remaining = await repo.listBackups();
    expect(remaining, hasLength(BackupPolicy.preRestoreKeep));
    await repo.restoreFromZipFile(remaining.first.path);
    expect(repo.notes.single.body, '当前稿');
  });

  test('恢复前校验：包内两篇笔记 ID 相同不能静默覆盖', () async {
    await store.saveNote(_note('keep'));
    final backup = _zip(<String, List<int>>{
      'notes/2026/11/a.md': utf8.encode(_note('a', body: '第一篇').encode()),
      'notes/2026/12/a.md': utf8.encode(_note('a', body: '第二篇').encode()),
    });
    await expectLater(
      store.backup.restoreFromZip(backup),
      throwsA(isA<BackupCorruptException>()),
    );
    expect((await store.loadNotes()).single.id, 'keep');
  });

  test('恢复前校验：清单声明的附件缺失时保留本地笔记和图片', () async {
    await store.saveNote(_note('keep'));
    final image = File(p.join(store.assetDirectoryOf('keep').path, '1.png'));
    await image.parent.create(recursive: true);
    await image.writeAsBytes(<int>[7]);
    final backup = _zip(<String, List<int>>{
      'notes/2026/11/a.md': utf8.encode(_note('a').encode()),
      'manifest.json': utf8.encode(jsonEncode(<String, Object>{
        'app': 'xiaoji',
        'schema': BackupPolicy.schemaVersion,
        'noteCount': 1,
        'assetCount': 1,
      })),
    });
    await expectLater(
      store.backup.restoreFromZip(backup),
      throwsA(isA<BackupCorruptException>()),
    );
    expect((await store.loadNotes()).single.id, 'keep');
    expect(await image.readAsBytes(), <int>[7]);
  });

  test('暂存加密失败：现有锁定笔记不被覆盖，新笔记也不落盘', () async {
    var sealCalls = 0;
    var failSeal = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'sealText') {
        if (failSeal) {
          throw PlatformException(code: 'seal_failed', message: '加密失败');
        }
        sealCalls += 1;
        return 'cipher-$sealCalls';
      }
      return null;
    });
    final Note locked = Note(
      id: '20261110-1000-lock',
      created: DateTime(2026, 11, 10, 10),
      updated: DateTime(2026, 11, 10, 10),
      locked: true,
      title: '机密',
      body: '原始密文对应正文',
    );
    await store.saveNote(locked);
    final String before = File(store.pathFor(locked)).readAsStringSync();

    // 明文备份同时含同 id 的锁定笔记与一条新笔记：恢复时需要重新加密。
    final Note plain = Note(
      id: locked.id,
      created: locked.created,
      updated: locked.updated,
      body: '备份明文',
    );
    final Uint8List backup = _zip(<String, List<int>>{
      'notes/2026/11/${locked.id}.md': utf8.encode(plain.encode()),
      'notes/2026/11/new.md': utf8.encode(_note('new', body: '新笔记').encode()),
    });
    failSeal = true;
    await expectLater(
      store.backup.restoreFromZip(backup),
      throwsA(isA<PlatformException>()),
    );
    expect(File(store.pathFor(locked)).readAsStringSync(), before);
    expect(
      (await store.loadNotes()).map((Note n) => n.id).toList(),
      <String>[locked.id],
    );
  });

  test('恢复在目录切换中途被杀：重新打开自动回滚到旧数据', () async {
    await store.saveNote(_note('old', body: '旧数据'));
    final Directory assets = store.assetDirectoryOf('old');
    await assets.create(recursive: true);
    await File(p.join(assets.path, 'old.png')).writeAsBytes(<int>[1]);

    // 模拟「旧目录已搬到 previous/，半成品 notes/ 已放上去」的崩溃现场。
    final Directory work =
        Directory(p.join(store.root.path, 'tmp', 'restore-crash'));
    final Directory previous = Directory(p.join(work.path, 'previous'));
    await previous.create(recursive: true);
    await store.notesDir.rename(p.join(previous.path, 'notes'));
    await store.assetsDir.rename(p.join(previous.path, 'assets'));
    final File fakeNew = File(p.join(store.notesDir.path, '2026', '11', 'half.md'));
    await fakeNew.parent.create(recursive: true);
    await fakeNew.writeAsString(
      _note('half', body: '半成品').encode(),
      flush: true,
    );
    await File(p.join(store.root.path, 'restore-journal.json')).writeAsString(
      jsonEncode(<String, Object?>{
        'workDir': work.path,
        'phase': 'prepared',
        'hadNotes': true,
        'hadAssets': true,
      }),
      flush: true,
    );

    // 重新打开（模拟下次启动）应恢复旧 notes/assets，并清掉半成品。
    final NoteStore reopened = await NoteStore.openAt(store.root);
    final Note loaded = (await reopened.loadNotes()).single;
    expect(loaded.id, 'old');
    expect(loaded.body, '旧数据');
    expect(
      await File(p.join(reopened.assetsDir.path, 'old', 'old.png')).exists(),
      isTrue,
    );
    expect(
      await File(p.join(reopened.root.path, 'restore-journal.json')).exists(),
      isFalse,
    );
    expect(await work.exists(), isFalse);
  });

  test('自动备份的无变化跳过不受 settings.json 写入影响', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'freeBytes') {
        return 1 << 40;
      }
      throw MissingPluginException();
    });
    await store.saveNote(_note('a', body: '内容'));
    final File? first = await store.backup
        .ensureAutoBackup(minimumInterval: Duration.zero);
    expect(first, isNotNull);

    // 外置备份成功时间等会写 settings.json；它不应触发新的自动备份。
    await store.saveSettings(
      const NoteSettings(theme: AppThemeMode.dark),
    );
    final File? second = await store.backup
        .ensureAutoBackup(minimumInterval: Duration.zero);
    expect(second, isNull, reason: '设置变化不等于笔记变化');
  });

  test('应用内备份排除 settings.json（避免 PIN 哈希进包）', () async {
    List<String> excludes = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'freeBytes') {
        return 1 << 40;
      }
      if (call.method == 'zipTree') {
        excludes = (call.arguments['excludes'] as List<Object?>).cast<String>();
        throw MissingPluginException();
      }
      throw MissingPluginException();
    });
    await store.saveNote(_note('a', body: '内容'));
    await store.saveSettings(
      const NoteSettings(pinHash: 'SECRET-HASH', pinSalt: 'SECRET-SALT'),
    );
    await store.backup.createBackupFile(name: 'manual-test.zip');
    expect(excludes, contains('settings.json'));
  });

  test('恢复后强制重建搜索索引：同 id 同 updated、正文不同也能搜到新词', () async {
    final NoteRepository repository = NoteRepository(store);
    await repository.load();
    final Note original = _note('same', body: '苹果');
    await repository.upsert(original, keepHistory: false);
    repository.setQuery('苹果');
    expect(repository.visibleNotes.map((Note n) => n.id), <String>['same']);

    final Uint8List backup = _zip(<String, List<int>>{
      'notes/2026/11/same.md':
          utf8.encode(_note('same', body: '香蕉').encode()),
    });
    await repository.restoreFromZip(backup);
    repository.setQuery('香蕉');
    expect(repository.visibleNotes.map((Note n) => n.id), <String>['same']);
    repository.setQuery('苹果');
    expect(repository.visibleNotes, isEmpty);
  });
}
