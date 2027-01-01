import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:path/path.dart' as p;

import '../models/note.dart';
import '../util/native_zip.dart';
import 'backup_archive.dart';
import 'backup_models.dart';
import 'note_store.dart';

/// 整库恢复事务：校验 → 暂存 → 生成恢复前快照 → 切换 → 提交。
///
/// 从 `BackupService` 拆出来单独一个类：这是全模块风险最高的部分（会搬动
/// 整个 `notes/` 与 `assets/` 目录），隔离后只需要关注「怎么保证失败不改动
/// 现有数据」，不用同时理解备份保留、空间轮换与导出格式。
class BackupRestore {
  BackupRestore(
    this._store, {
    required Future<void> Function() snapshot,
    required Future<void> Function() pruneSnapshots,
  })  : _snapshot = snapshot,
        _pruneSnapshots = pruneSnapshots;

  final NoteStore _store;

  /// 切换前生成当前数据的快照；失败必须抛出，恢复随之中止。
  final Future<void> Function() _snapshot;

  /// 提交成功后的旧快照轮换；失败不影响恢复结果（由调用方吞掉）。
  final Future<void> Function() _pruneSnapshots;

  /// 恢复切换日志：记录“旧目录搬去了哪里、切换前有没有 notes/assets”。
  ///
  /// 目录切换不是单个原子 syscall，进程若在两次 rename 之间被杀，下次启动
  /// 必须靠这份日志把旧目录搬回来；否则空目录会被当成当前数据。
  static const String _journalName = 'restore-journal.json';
  static int _seq = 0;

  Future<(int, int)> restoreFromZip(Uint8List bytes) =>
      _restore((directory) => _extractBytes(bytes, directory));

  Future<(int, int)> restoreFromZipFile(String zipPath) =>
      _restore((directory) async {
        try {
          await unzipTo(zipPath: zipPath, destDir: directory.path);
        } on MissingPluginException {
          await _extractBytes(await File(zipPath).readAsBytes(), directory);
        }
      });

  Future<(int, int)> _restore(Future<void> Function(Directory) extract) async {
    final work = await _createWorkDir();
    final extracted = Directory(p.join(work.path, 'extracted'));
    try {
      await extracted.create();
      await extract(extracted);
      return await _restoreFromDirectory(extracted, work);
    } finally {
      // 若回滚尚未完成，日志指向的 previous 仍是原始数据，留给下次启动；
      // 但 extracted / staging 里可能留着导出包解出来的明文（含锁定笔记），
      // 无论是否待回滚都立即删掉，缩短明文在磁盘上的滞留窗口。
      final bool pendingRecovery =
          await File(p.join(_store.root.path, _journalName)).exists();
      if (!pendingRecovery) {
        await _deleteDirectoryQuietly(work);
      } else {
        await _deleteDirectoryQuietly(extracted);
        await _deleteDirectoryQuietly(Directory(p.join(work.path, 'staging')));
      }
    }
  }

  Future<Directory> _createWorkDir() async {
    final Directory tmp = Directory(p.join(_store.root.path, 'tmp'));
    await tmp.create(recursive: true);
    final Directory work = Directory(
      p.join(
        tmp.path,
        'restore-${DateTime.now().microsecondsSinceEpoch}-${_seq++}',
      ),
    );
    await work.create(recursive: true);
    return work;
  }

  Future<void> _extractBytes(Uint8List bytes, Directory extracted) async {
    for (final entry in ZipDecoder().decodeBytes(bytes).files) {
      final name = entry.name.replaceAll('\\', '/');
      if (!entry.isFile || isRestoreSkippedEntry(name)) {
        continue;
      }
      final target = File(p.join(extracted.path, name));
      await target.parent.create(recursive: true);
      await target.writeAsBytes(entry.content as List<int>);
    }
  }

  /// 整库快照恢复：用备份里的笔记与附件整体替换当前 `notes/`、`assets/`。
  ///
  /// 流程分三段，任何一段失败都不会改动现有数据：
  ///  1. 预检：解析所有 `.md`，有损坏文件就整次取消；没有任何笔记则直接
  ///     返回 (0, 0)，不拿空包清空用户数据；
  ///  2. 暂存：把（必要时重新加密的）笔记与附件写到 `tmp/restore-*/staging`；
  ///  3. 切换：把旧目录移到 `previous/`，再放上新目录；中途出错立即回滚，
  ///     进程被杀则由 [recoverInterruptedRestore] 在下次启动时回滚。
  ///
  /// 回收站与历史版本不参与替换；暂存完成后、切换之前统一留一份当前快照。
  Future<(int, int)> _restoreFromDirectory(
    Directory directory,
    Directory work,
  ) async {
    final Map<String, Note> notes = <String, Note>{};
    final Map<String, File> pendingAssets = <String, File>{};
    var invalid = 0;

    await for (final entity
        in directory.list(recursive: true, followLinks: false)) {
      if (entity is! File) {
        continue;
      }
      final String name =
          p.relative(entity.path, from: directory.path).replaceAll('\\', '/');
      if (isRestoreSkippedEntry(name)) {
        continue;
      }
      if (name.startsWith('assets/')) {
        pendingAssets[name] = entity;
        continue;
      }
      if (!name.toLowerCase().endsWith('.md')) {
        continue;
      }
      try {
        final Note? note = Note.decode(
          await entity.readAsString(),
          fallbackId: p.basenameWithoutExtension(name),
        );
        if (note == null || notes.containsKey(note.id)) {
          invalid += 1;
          continue;
        }
        notes[note.id] = note;
      } catch (_) {
        invalid += 1;
      }
    }
    if (invalid > 0) {
      throw BackupCorruptException(invalid);
    }
    final manifest = File(p.join(directory.path, 'manifest.json'));
    if (await manifest.exists()) {
      BackupSummary.verified(
        await manifest.readAsString(),
        noteCount: notes.length,
        assetCount: pendingAssets.length,
      );
    }
    if (notes.isEmpty) {
      return (0, 0);
    }

    final Directory staging = Directory(p.join(work.path, 'staging'));
    final Directory stagingNotes = Directory(p.join(staging.path, 'notes'));
    final Directory stagingAssets = Directory(p.join(staging.path, 'assets'));
    await stagingNotes.create(recursive: true);
    await stagingAssets.create(recursive: true);

    // 本地仍处于锁定的笔记：备份里如果是明文（例如「导出锁定笔记」的包），
    // 恢复时不能把锁悄悄去掉。先一次性扫出锁定 id，避免逐条全盘搜索。
    final Set<String> localLockedIds = await _collectLockedIds();
    for (final Note original in notes.values) {
      Note note = original;
      if (!note.locked && localLockedIds.contains(note.id)) {
        note = note.copyWith(
          locked: true,
          title: note.title.isNotEmpty
              ? note.title
              : Note.deriveLockedTitle(note.body),
        );
      }
      final Note prepared =
          await _store.prepareNoteForDisk(note, replaceBody: true);
      final File target = File(
        p.join(stagingNotes.path, _store.relativeNotePath(prepared)),
      );
      await target.parent.create(recursive: true);
      await target.writeAsString(prepared.encode(), flush: true);
    }

    // 附件全部复制进暂存目录；附件只按 `assets/<noteId>/...` 保留，
    // 其余层级不合法条目忽略。失败时直接抛出，现有数据仍未被触碰。
    for (final MapEntry<String, File> entry in pendingAssets.entries) {
      final String relative = entry.key.substring('assets/'.length);
      final List<String> segments = relative.split('/');
      final String noteId = segments.first;
      if (noteId.isEmpty ||
          noteId == '.' ||
          noteId == '..' ||
          segments.length < 2) {
        continue;
      }
      final File target = File(p.join(stagingAssets.path, relative));
      await target.parent.create(recursive: true);
      await entry.value.copy(target.path);
    }

    await _snapshot();
    await _commitRestore(work, stagingNotes, stagingAssets);
    // 用户选中的可能正是最旧的恢复前快照，不能在读取前轮换掉它。
    await _pruneSnapshots();
    return (notes.length, 0);
  }

  Future<void> _commitRestore(
    Directory work,
    Directory stagingNotes,
    Directory stagingAssets,
  ) async {
    final Directory root = _store.root;
    final Directory previous = Directory(p.join(work.path, 'previous'));
    await previous.create(recursive: true);
    final Directory oldNotes = Directory(p.join(previous.path, 'notes'));
    final Directory oldAssets = Directory(p.join(previous.path, 'assets'));
    final bool hadNotes = await _store.notesDir.exists();
    final bool hadAssets = await _store.assetsDir.exists();

    await _writeJournal(root, <String, Object?>{
      'workDir': work.path,
      'phase': 'prepared',
      'hadNotes': hadNotes,
      'hadAssets': hadAssets,
    });

    try {
      if (hadNotes) {
        await _store.notesDir.rename(oldNotes.path);
      }
      if (hadAssets) {
        await _store.assetsDir.rename(oldAssets.path);
      }
      await stagingNotes.rename(_store.notesDir.path);
      await stagingAssets.rename(_store.assetsDir.path);
      await _writeJournal(root, <String, Object?>{
        'workDir': work.path,
        'phase': 'committed',
        'hadNotes': hadNotes,
        'hadAssets': hadAssets,
      });
      await _deleteJournal(root);
    } catch (error) {
      // 立即回滚；若连回滚都失败，日志仍在，下次启动会继续尝试。
      try {
        await _restorePrevious(root, previous,
            hadNotes: hadNotes, hadAssets: hadAssets);
        await _deleteJournal(root);
      } catch (_) {
        // 交给 recoverInterruptedRestore 处理。
      }
      rethrow;
    }
  }

  /// 把 `previous/` 里的旧目录搬回原位；原本没有的目录直接删掉新数据。
  static Future<void> _restorePrevious(
    Directory root,
    Directory previous, {
    required bool hadNotes,
    required bool hadAssets,
  }) async {
    await _restoreTree(
      current: Directory(p.join(root.path, 'notes')),
      previous: Directory(p.join(previous.path, 'notes')),
      hadOriginal: hadNotes,
    );
    await _restoreTree(
      current: Directory(p.join(root.path, 'assets')),
      previous: Directory(p.join(previous.path, 'assets')),
      hadOriginal: hadAssets,
    );
  }

  static Future<void> _restoreTree({
    required Directory current,
    required Directory previous,
    required bool hadOriginal,
  }) async {
    if (hadOriginal && await previous.exists()) {
      await _deleteDirectoryQuietly(current);
      await previous.rename(current.path);
    } else if (!hadOriginal) {
      await _deleteDirectoryQuietly(current);
    }
  }

  static Future<void> _writeJournal(
    Directory root,
    Map<String, Object?> data,
  ) async {
    final File journal = File(p.join(root.path, _journalName));
    final File tmp = File('${journal.path}.tmp');
    await tmp.writeAsString(jsonEncode(data), flush: true);
    await tmp.rename(journal.path);
  }

  static Future<void> _deleteJournal(Directory root) async {
    try {
      final File journal = File(p.join(root.path, _journalName));
      if (await journal.exists()) {
        await journal.delete();
      }
    } catch (_) {
      // 已提交时删不掉日志：下次启动按 committed 分支保留新数据并清理。
    }
  }

  /// 启动时收尾上次被中断的恢复。
  ///
  /// 若日志不是 committed，说明旧目录可能已经被移走、新目录还没放稳：
  /// 删掉当前半成品目录，把 `previous/` 里的旧目录搬回原位。提交后的
  /// 崩溃只清理临时目录，保留新数据。
  static Future<void> recoverInterruptedRestore(Directory root) async {
    final File journal = File(p.join(root.path, _journalName));
    bool exists;
    try {
      exists = await journal.exists();
    } catch (_) {
      return;
    }
    if (!exists) {
      return;
    }
    Map<String, dynamic>? data;
    try {
      final Object? decoded = jsonDecode(await journal.readAsString());
      if (decoded is Map<String, dynamic>) {
        data = decoded;
      }
    } catch (_) {
      data = null;
    }
    if (data == null) {
      try {
        await journal.delete();
      } catch (_) {
        // 坏日志删不掉也不阻塞启动。
      }
      return;
    }

    final String phase = data['phase'] is String ? data['phase'] as String : '';
    final bool hadNotes = data['hadNotes'] == true;
    final bool hadAssets = data['hadAssets'] == true;
    final String rawWork =
        data['workDir'] is String ? data['workDir'] as String : '';
    final String tmpRoot = p.normalize(p.join(root.path, 'tmp'));
    final String workPath = p.normalize(rawWork);
    final bool workInsideTmp =
        rawWork.isNotEmpty && p.isWithin(tmpRoot, workPath);

    try {
      if (workInsideTmp) {
        final Directory work = Directory(workPath);
        final Directory previous = Directory(p.join(work.path, 'previous'));
        if (phase != 'committed') {
          await _restorePrevious(root, previous,
              hadNotes: hadNotes, hadAssets: hadAssets);
        }
        await _deleteDirectoryQuietly(work);
      }
      try {
        await journal.delete();
      } catch (_) {
        // 已恢复的数据不受影响；日志下次启动再删。
      }
    } catch (_) {
      // 恢复失败：保留日志，下次启动继续尝试，绝不先删日志。
    }
  }

  /// 当前磁盘上处于锁定状态的笔记 id。
  Future<Set<String>> _collectLockedIds() async {
    final Set<String> ids = <String>{};
    final Directory notesDir = _store.notesDir;
    if (!await notesDir.exists()) {
      return ids;
    }
    try {
      await for (final entity
          in notesDir.list(recursive: true, followLinks: false)) {
        if (entity is! File || !entity.path.toLowerCase().endsWith('.md')) {
          continue;
        }
        try {
          final Note? note = Note.decode(
            await entity.readAsString(),
            fallbackId: p.basenameWithoutExtension(entity.path),
          );
          if (note != null && note.locked) {
            ids.add(note.id);
          }
        } catch (_) {
          // 单条坏文件不影响其余笔记的锁定判定。
        }
      }
    } catch (_) {
      // 读不全时保守使用已读到的部分。
    }
    return ids;
  }

  static Future<void> _deleteDirectoryQuietly(Directory directory) async {
    try {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    } catch (_) {
      // 删不掉（被占用）就保留，下次恢复或清理时再处理。
    }
  }
}
