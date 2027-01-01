import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/data/note_store.dart';
import 'package:xiaoji/data/backup_service.dart';
import 'package:xiaoji/editor/note_markdown_share.dart';
import 'package:xiaoji/util/attachment_limits.dart';

/// 附件导入与备份的空间保护。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel nativeChannel = MethodChannel('xiaoji/native');

  late Directory tempDir;

  Future<NoteStore> open({Directory? cache}) async {
    tempDir = Directory.systemTemp.createTempSync('xiaoji_attach_');
    addTearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });
    return NoteStore.openAt(
      Directory('${tempDir.path}/Xiaoji'),
      cacheDirectory: cache,
    );
  }

  /// 造一个指定大小的稀疏文件：不真正写盘，瞬间完成。
  Future<File> sparseFile(String path, int bytes) async {
    final File file = File(path);
    final RandomAccessFile handle = await file.open(mode: FileMode.write);
    await handle.truncate(bytes);
    await handle.close();
    return file;
  }

  Iterable<File> assetFiles(NoteStore store, String noteId) {
    final Directory directory = store.assetDirectoryOf(noteId);
    if (!directory.existsSync()) {
      return const <File>[];
    }
    return directory
        .listSync()
        .whereType<File>()
        .where((File file) => !file.path.endsWith('.lock'));
  }

  group('大小上限', () {
    test('超过 200 MB 的普通附件在拷贝之前就被拦下', () async {
      final NoteStore store = await open();
      final File source = await sparseFile('${tempDir.path}/big.bin', maxAttachmentBytes + 1);

      expect(
        () => store.importAttachment(noteId: 'n1', sourcePath: source.path),
        throwsA(isA<AttachmentTooLargeException>()),
      );
      expect(assetFiles(store, 'n1'), isEmpty, reason: '超限不应产生任何文件');
    });

    test('视频上限是 2 GB：超过被拦下，提示写的是 2 GB', () async {
      final NoteStore store = await open();
      final File source = await sparseFile('${tempDir.path}/big.mp4', maxVideoBytes + 1);

      AttachmentTooLargeException? caught;
      try {
        await store.importAttachment(noteId: 'n1', sourcePath: source.path);
      } on AttachmentTooLargeException catch (error) {
        caught = error;
      }
      expect(caught, isNotNull);
      expect(caught!.limit, maxVideoBytes);
      expect(caught.message('big.mp4'), '「big.mp4」超过 2 GB，未导入');
    });

    test('普通附件上限 200 MB，视频按扩展名或 MIME 识别', () {
      expect(attachmentLimitFor('a.pdf'), maxAttachmentBytes);
      expect(attachmentLimitFor('a.MP4'), maxVideoBytes);
      expect(attachmentLimitFor('a.bin', mime: 'video/quicktime'), maxVideoBytes);
      expect(isVideoFile('a.mov'), isTrue);
      expect(isVideoFile('a.mov.txt'), isFalse);
      expect(isVideoFile('a.txt', mime: 'text/plain'), isFalse);
    });

    test('小视频正常导入', () async {
      final NoteStore store = await open();
      final File source = File('${tempDir.path}/clip.mp4');
      await source.writeAsBytes(<int>[0, 1, 2, 3]);

      final String relative =
          await store.importAttachment(noteId: 'n1', sourcePath: source.path);
      expect(relative, 'assets/n1/1.mp4');
      expect(File(store.absoluteAssetPath(relative)).lengthSync(), 4);
    });
  });

  group('导入过程', () {
    test('取消导入：不留目标文件，也不留临时文件', () async {
      final NoteStore store = await open();
      final File source = await sparseFile('${tempDir.path}/large.bin', 21 * 1024 * 1024);

      var checks = 0;
      expect(
        () => store.importAttachment(
          noteId: 'n1',
          sourcePath: source.path,
          // 第一轮放行，让它真正开始拷贝；第二轮取消。
          isCancelled: () => ++checks > 1,
        ),
        throwsA(isA<AttachmentImportCancelled>()),
      );
      expect(assetFiles(store, 'n1'), isEmpty, reason: '取消后目录里不该有半截文件');
    });

    test('大文件导入会回报进度，最后到 100%', () async {
      final NoteStore store = await open();
      const int total = 21 * 1024 * 1024;
      final File source = await sparseFile('${tempDir.path}/large.bin', total);

      final List<int> progress = <int>[];
      final String relative = await store.importAttachment(
        noteId: 'n1',
        sourcePath: source.path,
        onProgress: (int copied, int reportedTotal) {
          expect(reportedTotal, total);
          progress.add(copied);
        },
      );
      expect(progress.first, 0);
      expect(progress.last, total);
      expect(File(store.absoluteAssetPath(relative)).lengthSync(), total);
    });

    test('源文件在应用缓存里：直接移动，不二次拷贝', () async {
      final Directory cache = Directory('${tempDir.path}/cache');
      cache.createSync(recursive: true);
      final NoteStore store = await open(cache: cache);
      final File source = File('${cache.path}/picked.jpg');
      await source.writeAsString('image-bytes');

      final String relative =
          await store.importAttachment(noteId: 'n1', sourcePath: source.path);

      expect(source.existsSync(), isFalse, reason: '缓存副本应被移走，不再占用空间');
      expect(File(store.absoluteAssetPath(relative)).readAsStringSync(), 'image-bytes');
    });

    test('源文件在缓存之外：拷贝，原文件保留', () async {
      final Directory cache = Directory('${tempDir.path}/cache');
      cache.createSync(recursive: true);
      final NoteStore store = await open(cache: cache);
      final File source = File('${tempDir.path}/download.pdf');
      await source.writeAsString('pdf-bytes');

      final String relative =
          await store.importAttachment(noteId: 'n1', sourcePath: source.path);

      expect(source.existsSync(), isTrue, reason: '用户的原文件不能被移走');
      expect(File(store.absoluteAssetPath(relative)).readAsStringSync(), 'pdf-bytes');
    });

    test('启动清理：删掉一小时前的 .tmp，不动新文件和正式附件', () async {
      final NoteStore store = await open();
      final Directory directory = store.assetDirectoryOf('n1');
      directory.createSync(recursive: true);
      final File stale = File('${directory.path}/1.jpg.7.tmp');
      final File fresh = File('${directory.path}/1.jpg.8.tmp');
      final File real = File('${directory.path}/1.jpg');
      for (final File file in <File>[stale, fresh, real]) {
        file.writeAsStringSync('x');
      }
      await stale.setLastModified(DateTime.now().subtract(const Duration(hours: 2)));

      await store.backup.cleanTempDir();

      expect(stale.existsSync(), isFalse);
      expect(fresh.existsSync(), isTrue, reason: '正在进行的写入不能被清掉');
      expect(real.existsSync(), isTrue);
    });

    test('启动清理：tmp 下的明文/临时恢复产物立即删除，不等 1 小时', () async {
      final NoteStore store = await open();
      final Directory tmp = Directory('${store.root.path}/tmp');
      tmp.createSync(recursive: true);
      // 导出锁定笔记留下的明文、解密后的恢复包、中断的恢复工作目录：
      // 进入维护时没有在途操作，必须立刻删掉，缩短明文滞留窗口。
      final File plain = File('${tmp.path}/plain-n1.md')..writeAsStringSync('secret');
      final File decoded = File('${tmp.path}/restore-decoded.zip')
        ..writeAsStringSync('zip');
      final Directory work = Directory('${tmp.path}/restore-123')
        ..createSync(recursive: true);
      File('${work.path}/n1.md').writeAsStringSync('secret');

      await store.backup.cleanTempDir();

      expect(plain.existsSync(), isFalse);
      expect(decoded.existsSync(), isFalse);
      expect(work.existsSync(), isFalse);
    });
  });

  group('备份空间', () {
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativeChannel, null);
    });

    /// 只实现 freeBytes，其余方法保持「原生通道不可用」。
    void mockFreeBytes(int? free) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativeChannel, (MethodCall call) async {
        if (call.method == 'freeBytes') {
          return free;
        }
        throw MissingPluginException();
      });
    }

    test('剩余空间不够：不开始备份，不留备份包，提示需要多少可用多少', () async {
      final NoteStore store = await open();
      await File('${store.notesDir.path}/2026/11/a.md').create(recursive: true);
      final File note = File('${store.notesDir.path}/2026/11/a.md');
      await note.writeAsString('正文');
      mockFreeBytes(1024);

      BackupSpaceException? caught;
      try {
        await store.backup.createBackupFile(name: 'manual-test.zip');
      } on BackupSpaceException catch (error) {
        caught = error;
      }

      expect(caught, isNotNull);
      expect(caught!.message, contains('空间不足'));
      expect(caught.message, contains('需要'));
      expect(caught.message, contains('可用'));
      expect(
        store.backupsDir.listSync().whereType<File>(),
        isEmpty,
        reason: '不够空间时不应产生任何备份文件',
      );
    });

    test('剩余空间充足：正常备份', () async {
      final NoteStore store = await open();
      await File('${store.notesDir.path}/2026/11/a.md')
          .create(recursive: true);
      await File('${store.notesDir.path}/2026/11/a.md').writeAsString('正文');
      mockFreeBytes(1 << 40);

      final File file = await store.backup.createBackupFile(name: 'manual-test.zip');
      expect(file.existsSync(), isTrue);
    });

    test('拿不到剩余空间（通道不可用）：不拦，正常备份', () async {
      final NoteStore store = await open();
      mockFreeBytes(null);

      final File file = await store.backup.createBackupFile(name: 'manual-test.zip');
      expect(file.existsSync(), isTrue);
    });

    test('空间不足先轮换最旧的自动备份，够用就停，不动手动备份', () async {
      final NoteStore store = await open();
      final File note = File('${store.notesDir.path}/2026/11/a.md');
      await note.create(recursive: true);
      await note.writeAsString('正文');

      // 三份 100MB 的全量备份：空间只够靠删旧备份腾出来。
      const int big = 100 * 1024 * 1024;
      final File oldAuto = await sparseFile(
        '${store.backupsDir.path}/auto-20261101-0000.zip',
        big,
      );
      final File newerAuto = await sparseFile(
        '${store.backupsDir.path}/auto-20261102-0000.zip',
        big,
      );
      final File manual = await sparseFile(
        '${store.backupsDir.path}/manual-20261102-0000.zip',
        big,
      );
      final DateTime now = DateTime.now();
      await oldAuto.setLastModified(now.subtract(const Duration(hours: 3)));
      await newerAuto.setLastModified(now.subtract(const Duration(hours: 2)));
      await manual.setLastModified(now.subtract(const Duration(hours: 1)));

      // 初始只剩 10MB：删掉一份 100MB 的旧备份后才有空间。
      final Map<String, int> initial = <String, int>{
        oldAuto.path: big,
        newerAuto.path: big,
        manual.path: big,
      };
      int freeNow() {
        var free = 10 * 1024 * 1024;
        for (final MapEntry<String, int> entry in initial.entries) {
          if (!File(entry.key).existsSync()) {
            free += entry.value;
          }
        }
        return free;
      }

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativeChannel, (MethodCall call) async {
        if (call.method == 'freeBytes') {
          return freeNow();
        }
        throw MissingPluginException();
      });

      final File created =
          await store.backup.createBackupFile(name: 'manual-20261102-1200.zip');
      expect(created.existsSync(), isTrue, reason: '腾出空间后备份应成功');
      expect(oldAuto.existsSync(), isFalse, reason: '先删最旧的一份自动备份');
      expect(newerAuto.existsSync(), isTrue, reason: '够用就停，不能删到一份不剩');
      expect(manual.existsSync(), isTrue, reason: '手动备份是用户主动留的，不参与轮换');
    });

    test('备份体积只统计正文与附件，排除备份、临时、版本目录与 settings.json', () async {
      final NoteStore store = await open();
      await File('${store.notesDir.path}/2026/11/a.md').create(recursive: true);
      await File('${store.notesDir.path}/2026/11/a.md').writeAsString('12345');
      await store.assetDirectoryOf('n1').create(recursive: true);
      await File('${store.assetDirectoryOf('n1').path}/1.jpg').writeAsString('1234567890');
      await File('${store.backupsDir.path}/old.zip').writeAsString('x' * 500);
      Directory('${store.root.path}/tmp').createSync(recursive: true);
      await File('${store.root.path}/tmp/export.zip').writeAsString('x' * 300);
      await File('${store.notesDir.path}/2026/11/b.md.3.tmp').writeAsString('x' * 100);
      // settings.json 不进入应用内备份，也不计入备份体积与「数据是否变化」。
      await store.settingsFile.writeAsString('{}');

      expect(await store.backup.backupSourceBytes(), 5 + 10);
    });
  });

  group('分享 Markdown', () {
    test('文件名来自正文首行：去掉 Markdown、非法字符并限长', () {
      expect(markdownFileName('周五回顾'), '周五回顾.md');
      expect(markdownFileName('a/b\\c:d*e?f"g<h>i|j'), 'a b c d e f g h i j.md');
      expect(markdownFileName('  '), '小记.md');
      expect(markdownFileName(''), '小记.md');
      expect(markdownFileName('x' * 100).length, 60 + 3);
      expect(markdownFileName('第一行\n第二行'), '第一行.md');
      expect(markdownFileName('# 标题\n正文'), '标题.md');
    });

    test('文件内容与正文逐字一致：不加 frontmatter、不加落款', () async {
      final Directory directory = Directory.systemTemp.createTempSync('xiaoji_md_share_');
      addTearDown(() => directory.deleteSync(recursive: true));
      const String body = '# 标题\n\n正文一段。\n\n- 列表项\n\n![](assets/n1/1.jpg)';

      final File file = await writeMarkdownShareFile(
        body: body,
        directory: directory,
      );

      expect(file.path, '${directory.path}/标题.md');
      expect(await file.readAsString(), body);
    });

    test('同一首行再分享一次：覆盖同一份文件，不堆积', () async {
      final Directory directory = Directory.systemTemp.createTempSync('xiaoji_md_share_');
      addTearDown(() => directory.deleteSync(recursive: true));

      await writeMarkdownShareFile(body: '# 标题\n第一版', directory: directory);
      await writeMarkdownShareFile(body: '# 标题\n第二版', directory: directory);

      final List<File> files = directory.listSync().whereType<File>().toList();
      expect(files, hasLength(1));
      expect(files.single.readAsStringSync(), '# 标题\n第二版');
    });
  });
}
