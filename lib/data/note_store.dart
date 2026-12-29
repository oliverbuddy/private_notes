import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/note.dart';
import '../models/note_settings.dart';
import '../security/security_service.dart';
import '../util/attachment_limits.dart';
import '../util/date_format.dart';
import 'backup_service.dart';
import 'search_index.dart';

/// 文件布局：
///
/// ```
/// <appDocuments>/Xiaoji/
///   notes/<yyyy>/<MM>/<id>.md
///   assets/<noteId>/1.jpg
///   trash/<noteId>/{note.md, assets/, meta.json}
///   backups/{auto-YYYYMMDD.zip, pre-restore-*.zip}
///   settings.json
/// ```
///
/// 说明：Android 上 `<appDocuments>` 是 `/data/user/0/<包名>/app_flutter`，
/// 属于应用私有目录，系统「文件」管理器看不到；换机/卸载前必须走「导出」。
class NoteStore {
  NoteStore._(this.root);

  static const SecurityService _security = SecurityService();

  /// 原子写的临时文件序号（见 [saveNote]）。
  static int _tmpSeq = 0;

  /// `<appDocuments>/Xiaoji`
  final Directory root;

  /// 备份/导出/恢复/清单/清理。
  ///
  /// 整库打包与笔记日常读写关注点不同（空间、大文件、隐私），拆到
  /// [BackupService] 里；这里只是按需构造，不持有额外状态。
  late final BackupService backup = BackupService(this);

  static const String _rootName = 'Xiaoji';

  static Future<NoteStore> create() async {
    final documents = await getApplicationDocumentsDirectory();
    return openAt(Directory(p.join(documents.path, _rootName)));
  }

  /// 测试或迁移时可以指定目录。
  ///
  /// [cacheDirectory] 是应用缓存目录（源文件在里面时附件直接移动、不拷贝）；
  /// 不传则运行时通过 path_provider 获取。
  static Future<NoteStore> openAt(
    Directory directory, {
    Directory? cacheDirectory,
  }) async {
    final store = NoteStore._(directory);
    store._cacheDirectory = cacheDirectory;
    // 上次恢复若在目录切换中途被系统杀掉，先按日志回滚到恢复前状态，
    // 再补建目录；顺序反了会把空目录当成“当前数据”，回滚就找不到旧目录了。
    await BackupService.recoverInterruptedRestore(directory);
    await store.ensureDirectories();
    await store._migrateLegacyTrash();
    return store;
  }

  /// 应用缓存目录；为 null 时用 path_provider 现取（见 [_isInAppCache]）。
  Directory? _cacheDirectory;

  Directory get notesDir => Directory(p.join(root.path, 'notes'));

  Directory get assetsDir => Directory(p.join(root.path, 'assets'));

  Directory get trashDir => Directory(p.join(root.path, 'trash'));

  /// 历史版本目录：`versions/<noteId>/<时间戳>.md`。
  ///
  /// 存的是「保存前的原始文件字节」（锁定笔记即密文），所以不需要解密，
  /// 也不会产生明文副本；目录本身排除在备份/导出之外。
  Directory get versionsDir => Directory(p.join(root.path, 'versions'));

  Directory get backupsDir => Directory(p.join(root.path, 'backups'));

  File get settingsFile => File(p.join(root.path, 'settings.json'));

  /// 搜索索引（派生数据，不进备份/导出，删掉自动重建）。
  String get searchIndexPath =>
      p.join(root.path, 'index', 'search-v${SearchIndex.schemaVersion}.db');

  Future<void> ensureDirectories() async {
    await root.create(recursive: true);
    await notesDir.create(recursive: true);
    await assetsDir.create(recursive: true);
    await trashDir.create(recursive: true);
    await versionsDir.create(recursive: true);
    await backupsDir.create(recursive: true);
  }

  /// 笔记相对 `notes/` 的落盘路径（`<年>/<月>/<id>.md`）。
  ///
  /// 备份恢复先在暂存目录按同一路径排好整棵树，再整体切换；两边共用
  /// 这个方法，避免恢复后的笔记落到与日常保存不同的位置。
  String relativeNotePath(Note note) {
    final created = note.created.toLocal();
    final month = created.month.toString().padLeft(2, '0');
    return p.join('${created.year}', month, '${note.id}.md');
  }

  /// 笔记的落盘路径。按年月分目录，避免单目录塞几千个文件后 iOS 上变慢。
  String pathFor(Note note) =>
      p.join(notesDir.path, relativeNotePath(note));

  /// 把 markdown 里的相对路径（`assets/<id>/1.jpg`）还原成绝对路径。
  String absoluteAssetPath(String relativePath) {
    if (p.isAbsolute(relativePath)) {
      return relativePath;
    }
    return p.join(root.path, relativePath);
  }

  /// 解析正文里的资源路径，并保证结果落在数据目录内。
  ///
  /// 正文可以来自导入的第三方 Markdown：`![](../../secret)` 或
  /// `/data/data/其它应用/…` 这类路径不该让 app 去读、更不该交给系统
  /// 查看器打开。应用自己写入的资源永远是 `assets/<noteId>/…` 相对路径，
  /// 所以「越界即拒绝」不会误伤正常数据。
  ///
  /// 返回 null 表示路径越界；调用方按「文件不存在」处理即可，不要给用户
  /// 暴露具体原因（避免把可探测的路径信息回显出来）。
  String? resolveAssetPath(String path) {
    final String rootPath = p.normalize(root.path);
    final String candidate = p.normalize(
      p.isAbsolute(path) ? path : p.join(rootPath, path),
    );
    if (candidate == rootPath || !p.isWithin(rootPath, candidate)) {
      return null;
    }
    return candidate;
  }

  Directory assetDirectoryOf(String noteId) =>
      Directory(p.join(assetsDir.path, noteId));

  /// 读取全部笔记。
  ///
  /// 单条解析失败就跳过：用户可能在「文件」App 里手改过某个 .md，
  /// 一条坏文件绝不能导致整个 app 白屏。
  ///
  /// 先收集文件再 8 路并发读取：串行 `await readAsString` 在几千条笔记
  /// 时会把冷启动拖到秒级（每条都要等一次 I/O），并发后只剩最后一轮
  /// 的耗时。结果按原顺序落位，列表顺序与旧版一致。
  Future<List<Note>> loadNotes() async {
    final result = <Note>[];
    if (!await notesDir.exists()) {
      return result;
    }
    final List<File> files = <File>[];
    await for (final entity
        in notesDir.list(recursive: true, followLinks: false)) {
      if (entity is! File) {
        continue;
      }
      if (!entity.path.toLowerCase().endsWith('.md')) {
        continue;
      }
      files.add(entity);
    }
    final List<Note?> parsed = List<Note?>.filled(files.length, null);
    int cursor = 0;
    Future<void> worker() async {
      while (true) {
        // 取值与自增之间没有 await：单线程事件循环下不会重复领取。
        final int index = cursor;
        cursor++;
        if (index >= files.length) {
          return;
        }
        try {
          final raw = await files[index].readAsString();
          final note = Note.decode(
            raw,
            fallbackId: p.basenameWithoutExtension(files[index].path),
          );
          if (note != null) {
            // 锁定笔记：正文是密文，内存里不能保留（否则列表摘要/搜索
            // 会把 base64 当正文显示）。打开时再按需解密。
            parsed[index] = note.locked &&
                    note.body.startsWith(Note.lockEnvelopePrefix)
                ? note.copyWith(body: '')
                : note;
          }
        } catch (_) {
          // 忽略坏文件，继续读下一条。
        }
      }
    }

    // 8 路并发：手机存储的顺序读吞吐有限，再高收益很小，反而和 UI 抢 IO。
    final int workers = files.length < 8 ? files.length : 8;
    await Future.wait(<Future<void>>[
      for (var i = 0; i < workers; i++) worker(),
    ]);
    for (final note in parsed) {
      if (note != null) {
        result.add(note);
      }
    }
    return result;
  }

  /// 写入一条笔记。
  ///
  /// 先写 `.tmp` 再 rename：写大图片/长文本时进程被杀，rename 是原子操作，
  /// 所以用户要么看到旧内容，要么看到新内容，绝不会看到半截文件。
  Future<void> saveNote(Note note, {bool keepHistory = true}) async {
    // 锁定笔记：正文在落盘前加密成信封。
    // 恢复备份时 body 已经是信封（以 XIAOJI-LOCK-1: 开头），不能再加一层。
    final Note toWrite = await prepareNoteForDisk(note);
    final target = File(pathFor(toWrite));
    await target.parent.create(recursive: true);
    // 先记下覆盖前磁盘上的锁定状态：用于判断这次保存是否发生了
    // 明文 ↔ 密文切换（锁定 / 取消锁定）。
    bool? previousLocked;
    if (await target.exists()) {
      try {
        final Note? old = Note.decode(
          await target.readAsString(),
          fallbackId: toWrite.id,
        );
        previousLocked = old?.locked;
      } catch (_) {
        // 旧文件读不出（损坏等）：按正常覆盖走，不阻断保存。
      }
    }
    // 覆盖前给旧内容留一版：版本是「保存前的原始字节」，锁定笔记即密文。
    if (keepHistory && await target.exists()) {
      try {
        await _snapshotBeforeOverwrite(
          noteId: toWrite.id,
          target: target,
          nextBody: toWrite.body,
        );
      } catch (error) {
        // 历史版本只是保险，写失败绝不能拦住正文保存。
        debugPrint('写入历史版本失败（不影响保存）：$error');
      }
    }
    // 锁定状态切换：把该笔记已有的历史版本统一成新状态 ——
    // 锁定后磁盘上不能残留明文旧稿；解锁后旧版本也不能还是密文
    // （否则历史版本预览会显示成一串密文符号）。
    if (previousLocked != null && previousLocked != toWrite.locked) {
      try {
        await syncVersionsLockState(toWrite.id, locked: toWrite.locked);
      } catch (error) {
        // 转换失败时锁定场景宁可丢弃历史版本，也不能留明文。
        if (toWrite.locked) {
          try {
            final Directory versions = versionDirectoryOf(toWrite.id);
            if (await versions.exists()) {
              await versions.delete(recursive: true);
            }
          } catch (_) {
            // 删不掉时交给启动维护继续清理。
          }
        }
        debugPrint('转换历史版本锁定状态失败（不影响保存）：$error');
      }
    }
    // 临时文件名带序号：同一条笔记可能有两笔保存同时在飞（例如防抖保存
    // 和「锁定笔记」的强制保存），共用一个 `.tmp` 会互相截断内容。
    // 仍然以 `.tmp` 结尾，备份/恢复/导出都按这个后缀跳过临时文件。
    final tmp = File('${target.path}.${_tmpSeq++}.tmp');
    await tmp.writeAsString(toWrite.encode(), flush: true);
    await tmp.rename(target.path);
  }

  /// 把一条笔记整理成“可直接写盘”的形态：锁定笔记补上密文信封。
  ///
  /// 日常保存与备份恢复的暂存写入共用这一处，保证两边加密口径一致。
  /// 内存里正文为空串的锁定笔记（见 [loadNotes]）沿用磁盘上已有的密文；
  /// 已有信封（恢复备份）则原样保留，不重复加密。
  Future<Note> prepareNoteForDisk(Note note) async {
    if (!note.locked || note.body.startsWith(Note.lockEnvelopePrefix)) {
      return note;
    }
    if (note.body.isEmpty) {
      final existing = await readLockedEnvelope(note.id);
      if (existing != null) {
        return note.copyWith(body: '${Note.lockEnvelopePrefix}$existing');
      }
      final sealed = await _security.sealText('');
      return note.copyWith(body: '${Note.lockEnvelopePrefix}$sealed');
    }
    final sealed = await _security.sealText(note.body);
    return note.copyWith(body: '${Note.lockEnvelopePrefix}$sealed');
  }

  /// 是否存在该笔记文件（用于判断恢复/覆盖场景）。
  Future<bool> noteFileExists(Note note) => File(pathFor(note)).exists();

  // ---------------------------------------------------------------------------
  // 历史版本
  // ---------------------------------------------------------------------------

  /// 同一篇笔记两次快照的最小间隔；当天第一版不受此限制。
  static const Duration _versionThrottle = Duration(minutes: 10);
  static const int _versionKeepRecent = 20;
  static const int _versionKeepDays = 30;

  final RegExp _versionName = RegExp(
    r'^(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})-(\d{3})$',
  );

  Directory versionDirectoryOf(String noteId) =>
      Directory(p.join(versionsDir.path, noteId));

  /// 覆盖前把旧文件留一版。
  ///
  /// 规则：
  ///  - 正文（锁定笔记是密文）没变 → 不留；
  ///  - 与最新一版内容相同 → 不留（去重）；
  ///  - 距最新一版不足 10 分钟且当天已有版本 → 不留（节流）；
  ///  - 当天还没有版本 → 强制留一版（每天至少一个还原点）。
  Future<void> _snapshotBeforeOverwrite({
    required String noteId,
    required File target,
    required String nextBody,
    bool force = false,
  }) async {
    final String oldRaw = await target.readAsString();
    final Note? oldNote = Note.decode(oldRaw, fallbackId: noteId);
    if (!force && oldNote != null && oldNote.body == nextBody) {
      return;
    }

    final Directory directory = versionDirectoryOf(noteId);
    await directory.create(recursive: true);
    final List<NoteVersion> versions = await _listVersionFiles(noteId);
    final DateTime now = DateTime.now();
    if (versions.isNotEmpty && !force) {
      final NoteVersion newest = versions.first;
      if (await newest.file.readAsString() == oldRaw) {
        return;
      }
      if (isSameDay(newest.time, now) &&
          now.difference(newest.time) < _versionThrottle) {
        return;
      }
    }

    final File file = File(p.join(directory.path, '${_versionStamp(now)}.md'));
    final File tmp = File('${file.path}.${_tmpSeq++}.tmp');
    await tmp.writeAsString(oldRaw, flush: true);
    await tmp.rename(file.path);
    await _pruneVersions(noteId);
  }

  String _versionStamp(DateTime time) {
    final t = time.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    String three(int v) => v.toString().padLeft(3, '0');
    return '${t.year}${two(t.month)}${two(t.day)}-'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}-${three(t.millisecond)}';
  }

  DateTime? _parseVersionTime(String name) {
    final RegExpMatch? match = _versionName.firstMatch(name);
    if (match == null) {
      return null;
    }
    int part(int index) => int.tryParse(match.group(index) ?? '') ?? 0;
    final DateTime parsed = DateTime(
      part(1),
      part(2),
      part(3),
      part(4),
      part(5),
      part(6),
      part(7),
    );
    return parsed;
  }

  Future<List<NoteVersion>> _listVersionFiles(String noteId) async {
    final Directory directory = versionDirectoryOf(noteId);
    if (!await directory.exists()) {
      return const <NoteVersion>[];
    }
    final List<NoteVersion> versions = <NoteVersion>[];
    await for (final FileSystemEntity entity in directory.list()) {
      if (entity is! File ||
          !entity.path.toLowerCase().endsWith('.md') ||
          entity.path.endsWith('.tmp')) {
        continue;
      }
      final String name = p.basenameWithoutExtension(entity.path);
      final DateTime? time = _parseVersionTime(name);
      if (time == null) {
        continue;
      }
      final int size = await entity.length();
      versions.add(NoteVersion(file: entity, time: time, size: size));
    }
    versions.sort(
      (NoteVersion a, NoteVersion b) => b.time.compareTo(a.time),
    );
    return versions;
  }

  /// 列出某篇笔记的历史版本（新到旧）。
  Future<List<NoteVersion>> listVersions(String noteId) =>
      _listVersionFiles(noteId);

  /// 读取某个版本的原始文件内容（含 frontmatter）。
  Future<String> readVersion(NoteVersion version) =>
      version.file.readAsString();

  /// 恢复到某个版本。
  ///
  /// 恢复前强制把当前内容留一版（可撤销）。恢复后的锁定状态跟随
  /// **当前笔记**：锁定笔记继续保持锁定（旧明文版本会重新加密）；
  /// 未锁定笔记保持未锁定（旧密文版本会先解密，解不开则拒绝恢复，
  /// 绝不把密文写进明文笔记）。
  Future<Note?> restoreVersion(Note current, NoteVersion version) async {
    final String raw = await version.file.readAsString();
    final Note? restored = Note.decode(raw, fallbackId: current.id);
    if (restored == null) {
      return null;
    }
    final bool locked = current.locked;
    String body = restored.body;
    if (!locked && body.startsWith(Note.lockEnvelopePrefix)) {
      try {
        body = await _security.openText(
          body.substring(Note.lockEnvelopePrefix.length),
        );
      } catch (_) {
        // 解不开的密文版本不能写进未锁定笔记（会变成乱码）。
        return null;
      }
    }
    final File target = File(pathFor(current));
    if (await target.exists()) {
      final Note? old = Note.decode(
        await target.readAsString(),
        fallbackId: current.id,
      );
      await _snapshotBeforeOverwrite(
        noteId: current.id,
        target: target,
        nextBody: old?.body ?? '',
        force: true,
      );
    }
    final Note toWrite = restored.copyWith(
      id: current.id,
      locked: locked,
      // 旧快照可能是「编辑丢标题」时期留下的：沿用当前标题，
      // 否则恢复后列表会退回「已锁定」；未锁定笔记不留标题副本。
      title: locked
          ? (restored.title.isEmpty ? current.title : restored.title)
          : '',
      body: body,
    );
    await saveNote(toWrite, keepHistory: false);
    // 把历史版本统一成当前锁定状态（兼容旧版本遗留的混合状态）。
    try {
      await syncVersionsLockState(current.id, locked: locked);
    } catch (_) {
      // 版本转换失败不影响本次恢复结果。
    }
    if (locked) {
      try {
        // 编辑器需要明文；密文版本在这里解密，明文版本直接返回。
        final String plain = await readNoteBody(toWrite);
        return toWrite.copyWith(body: plain);
      } catch (_) {
        // 解密失败（密钥失效）：保持原样，界面只展示「已锁定」。
      }
    }
    return toWrite;
  }

  /// 保留最近 20 版 + 最近 30 天每天最新一版，其余删除。
  Future<void> _pruneVersions(String noteId) async {
    final List<NoteVersion> versions = await _listVersionFiles(noteId);
    if (versions.isEmpty) {
      return;
    }
    final Set<String> keep = <String>{};
    for (var i = 0; i < versions.length && i < _versionKeepRecent; i++) {
      keep.add(versions[i].file.path);
    }
    final DateTime now = DateTime.now();
    final Set<String> days = <String>{};
    for (final NoteVersion version in versions) {
      if (now.difference(version.time).inDays > _versionKeepDays) {
        continue;
      }
      final String day =
          '${version.time.year}-${version.time.month}-${version.time.day}';
      if (days.add(day)) {
        keep.add(version.file.path);
      }
    }
    for (final NoteVersion version in versions) {
      if (keep.contains(version.file.path)) {
        continue;
      }
      try {
        await version.file.delete();
      } catch (_) {
        // 单个版本删不掉不影响其它文件。
      }
    }
  }

  /// 删除笔记：**整体**移进 `trash/<id>/`（正文 + 附件 + 元信息）。
  ///
  /// 之前的实现只留正文、把附件目录直接删掉 —— 删错了图就永远找不回。
  /// 现在三样一起进回收站，[restoreFromTrash] 能原样还原。
  Future<void> deleteNote(Note note) async {
    final directory = trashDirectoryOf(note.id);
    await directory.create(recursive: true);

    // 同一 id 之前删过（极端情况）：先挪走旧的，避免覆盖后无法还原。
    // `Directory.list()` 返回 Stream，用 Stream.isEmpty 判空。
    final bool hasExisting =
        !await directory.list(followLinks: false).isEmpty;
    if (hasExisting) {
      final stamp = DateTime.now().millisecondsSinceEpoch;
      await _moveDirectory(directory, Directory('${directory.path}-$stamp'));
      await directory.create(recursive: true);
    }

    final file = File(pathFor(note));
    if (await file.exists()) {
      await _moveFile(file, File(p.join(directory.path, 'note.md')));
    }
    final assets = assetDirectoryOf(note.id);
    if (await assets.exists()) {
      await _moveDirectory(assets, Directory(p.join(directory.path, 'assets')));
    }
    // 历史版本跟着笔记一起进回收站，避免留下孤儿目录。
    final versions = versionDirectoryOf(note.id);
    if (await versions.exists()) {
      await _moveDirectory(
        versions,
        Directory(p.join(directory.path, 'versions')),
      );
    }

    final meta = <String, Object?>{
      'id': note.id,
      'deletedAt': DateTime.now().toIso8601String(),
      'created': note.created.toIso8601String(),
      'updated': note.updated.toIso8601String(),
      'tags': note.tags,
      'pinned': note.pinned,
      'locked': note.locked,
    };
    await File(p.join(directory.path, 'meta.json'))
        .writeAsString(jsonEncode(meta), flush: true);
  }

  /// 回收站里某条笔记的目录。
  Directory trashDirectoryOf(String noteId) =>
      Directory(p.join(trashDir.path, noteId));

  /// 列出回收站条目（按删除时间倒序）。
  ///
  /// 兼容旧版遗留的 `trash/<id>.md` 平铺文件：读不到 meta 时用文件
  /// 修改时间兜底，界面提示「附件已丢失」。
  Future<List<TrashedNote>> listTrash() async {
    final result = <TrashedNote>[];
    if (!await trashDir.exists()) {
      return result;
    }
    try {
      await for (final entity in trashDir.list(followLinks: false)) {
      if (entity is Directory) {
        final metaFile = File(p.join(entity.path, 'meta.json'));
        final noteFile = File(p.join(entity.path, 'note.md'));
        if (!await noteFile.exists()) {
          continue;
        }
        String id = p.basename(entity.path);
        DateTime deletedAt = await noteFile.lastModified();
        List<String> tags = const <String>[];
        bool hasAssets =
            await Directory(p.join(entity.path, 'assets')).exists();
        String title = '';
        bool locked = false;
        try {
          final raw = await noteFile.readAsString();
          final note = Note.decode(
            raw,
            fallbackId: p.basenameWithoutExtension(noteFile.path),
          );
          if (note != null) {
            locked = note.locked;
            tags = note.tags;
            // 锁定笔记用明文标题；旧数据没有标题时退回「已锁定」。
            title = locked ? note.title : _firstLine(note.body);
          }
        } catch (_) {
          // 坏文件：仍列出来，恢复时再报错。
        }
        if (await metaFile.exists()) {
          try {
            final decoded = jsonDecode(await metaFile.readAsString());
            if (decoded is Map<String, dynamic>) {
              final rawId = decoded['id'];
              if (rawId is String && rawId.isNotEmpty) {
                id = rawId;
              }
              final rawDeleted = decoded['deletedAt'];
              final parsed =
                  rawDeleted is String ? DateTime.tryParse(rawDeleted) : null;
              if (parsed != null) {
                deletedAt = parsed;
              }
              final rawTags = decoded['tags'];
              if (rawTags is List) {
                tags = rawTags.whereType<String>().toList();
              }
            }
          } catch (_) {
            // meta 坏了不影响恢复正文，用默认值继续。
          }
        }
        result.add(TrashedNote(
          id: id,
          directory: entity,
          deletedAt: deletedAt,
          tags: tags,
          hasAssets: hasAssets,
          title: title,
          locked: locked,
        ));
      } else if (entity is File &&
          entity.path.toLowerCase().endsWith('.md')) {
        // 旧版遗留：只有正文，附件已丢失。
        String legacyTitle = '';
        try {
          final note = Note.decode(
            await entity.readAsString(),
            fallbackId: p.basenameWithoutExtension(entity.path),
          );
          legacyTitle = note == null ? '' : _firstLine(note.body);
        } catch (_) {
          // 坏文件不阻断列表。
        }
        result.add(TrashedNote(
          id: p.basenameWithoutExtension(entity.path),
          directory: entity,
          deletedAt: await entity.lastModified(),
          tags: const <String>[],
          hasAssets: false,
          legacyFile: true,
          title: legacyTitle,
        ));
      }
    }
    } catch (_) {
      // 目录在读取过程中被删（清理任务/外部操作）：返回已读到的部分。
      return result;
    }
    result.sort((a, b) => b.deletedAt.compareTo(a.deletedAt));
    return result;
  }

  /// 从回收站恢复：正文写回 notes/，附件搬回 assets/。
  ///
  /// 返回恢复后的 Note（解析失败返回 null，条目保持原样供人工处理）。
  Future<Note?> restoreFromTrash(TrashedNote trashed) async {
    final entity = trashed.directory;
    if (trashed.legacyFile) {
      final file = entity as File;
      final raw = await file.readAsString();
      final note = Note.decode(
        raw,
        fallbackId: p.basenameWithoutExtension(file.path),
      );
      if (note == null) {
        return null;
      }
      await saveNote(note, keepHistory: false);
      await file.delete();
      return note;
    }

    final directory = entity as Directory;
    final noteFile = File(p.join(directory.path, 'note.md'));
    if (!await noteFile.exists()) {
      return null;
    }
    final raw = await noteFile.readAsString();
    final note = Note.decode(raw, fallbackId: trashed.id);
    if (note == null) {
      return null;
    }
    await saveNote(note, keepHistory: false);
    final assets = Directory(p.join(directory.path, 'assets'));
    if (await assets.exists()) {
      final target = assetDirectoryOf(note.id);
      if (await target.exists()) {
        await target.delete(recursive: true);
      }
      await _moveDirectory(assets, target);
    }
    final versions = Directory(p.join(directory.path, 'versions'));
    if (await versions.exists()) {
      final target = versionDirectoryOf(note.id);
      if (await target.exists()) {
        await target.delete(recursive: true);
      }
      await _moveDirectory(versions, target);
    }
    await directory.delete(recursive: true);
    return note;
  }

  /// 按笔记 id 从回收站找回（删除后 SnackBar 撤销用）。
  Future<Note?> restoreTrashById(String noteId) async {
    final entries = await listTrash();
    for (final entry in entries) {
      if (entry.id != noteId) {
        continue;
      }
      return restoreFromTrash(entry);
    }
    return null;
  }

  /// 彻底删除一条回收站条目（正文与附件一起消失）。
  Future<void> purgeTrash(TrashedNote trashed) async {
    final entity = trashed.directory;
    if (await entity.exists()) {
      await entity.delete(recursive: true);
    }
  }

  /// 清空回收站。
  Future<void> purgeAllTrash() async {
    if (!await trashDir.exists()) {
      return;
    }
    await for (final entity in trashDir.list(followLinks: false)) {
      await entity.delete(recursive: true);
    }
  }

  /// 清理超过 [retention] 的回收站条目（默认 30 天）。
  ///
  /// 返回清理条数。启动时调用一次，避免回收站无限增长。
  Future<int> purgeExpiredTrash({
    Duration retention = const Duration(days: 30),
  }) async {
    final entries = await listTrash();
    final now = DateTime.now();
    var removed = 0;
    for (final entry in entries) {
      if (now.difference(entry.deletedAt) < retention) {
        continue;
      }
      try {
        await purgeTrash(entry);
        removed += 1;
      } catch (_) {
        // 条目正被其它流程删除：跳过即可。
      }
    }
    return removed;
  }

  /// 旧版 `trash/<id>.md` 平铺结构无需迁移到目录结构：
  /// [listTrash] 已兼容读取，恢复时直接写回 notes/ 即可。
  Future<void> _migrateLegacyTrash() async {
    // 预留钩子：未来若回收站结构再变，从这里做一次性迁移。
  }

  /// 移动文件，跨设备 rename 失败时退化为复制 + 删除。
  Future<void> _moveFile(File source, File target) async {
    await target.parent.create(recursive: true);
    try {
      await source.rename(target.path);
    } on FileSystemException {
      await source.copy(target.path);
      await source.delete();
    }
  }

  /// 移动目录，跨设备时退化为递归复制 + 删除。
  Future<void> _moveDirectory(Directory source, Directory target) async {
    await target.parent.create(recursive: true);
    try {
      await source.rename(target.path);
    } on FileSystemException {
      await _copyTree(source, target);
      await source.delete(recursive: true);
    }
  }

  /// 大文件导入进度回调的门槛：低于它拷贝瞬间完成，不需要进度。
  static const int _importProgressThreshold = 20 * 1024 * 1024;

  /// 把外部文件拷进笔记自己的附件目录，返回写进 markdown 的相对路径。
  ///
  /// 序号用「当前最大序号 + 1」而不是时间戳：`1.jpg` `2.jpg` 更可读，
  /// 也方便用户在「文件」App 里手动收拾。
  ///
  /// - 所有入口（编辑器插入、系统分享、「打开方式」）的大小上限都在这里
  ///   统一判断：普通附件 200 MB、视频 2 GB，超限在拷贝之前就拦下；
  /// - 源文件本来就在应用缓存里（文件选择器、相册、相机、系统分享都会先
  ///   拷一份到缓存）时直接移动，不二次拷贝；
  /// - 其余情况流式拷到临时文件、完成后改名：中途失败或进程被杀，不会
  ///   留下半截附件。
  ///
  /// 超过 [_importProgressThreshold] 的文件通过 [onProgress] 回报进度，
  /// [isCancelled] 返回 true 时中止并抛出 [AttachmentImportCancelled]。
  Future<String> importAttachment({
    required String noteId,
    required String sourcePath,
    void Function(int copied, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final directory = assetDirectoryOf(noteId);
    await directory.create(recursive: true);

    var maxIndex = 0;
    await for (final entity in directory.list()) {
      if (entity is! File) {
        continue;
      }
      final match = RegExp(r'^(\d+)\.').firstMatch(p.basename(entity.path));
      if (match == null) {
        continue;
      }
      final index = int.tryParse(match.group(1)!);
      if (index != null && index > maxIndex) {
        maxIndex = index;
      }
    }

    final File source = File(sourcePath);
    final int bytes = await source.length();
    final int limit = attachmentLimitFor(sourcePath);
    if (bytes > limit) {
      throw AttachmentTooLargeException(bytes: bytes, limit: limit);
    }

    var extension = p.extension(sourcePath).toLowerCase();
    if (extension.isEmpty) {
      extension = '.bin';
    }
    final fileName = '${maxIndex + 1}$extension';
    final String relative = 'assets/$noteId/$fileName';
    final File target = File(p.join(directory.path, fileName));

    if (await _isInAppCache(source.path)) {
      try {
        await source.rename(target.path);
        return relative;
      } on FileSystemException {
        // 跨设备等罕见情况移动不了：退回拷贝。
      }
    }

    final tmp = File('${target.path}.${_tmpSeq++}.tmp');
    try {
      if (bytes > _importProgressThreshold) {
        await _copyWithProgress(
          source,
          tmp,
          total: bytes,
          onProgress: onProgress,
          isCancelled: isCancelled,
        );
      } else {
        await source.copy(tmp.path);
      }
      await tmp.rename(target.path);
    } catch (_) {
      // 失败不留半截文件（取消、磁盘满、进程外部中断由 cleanTempDir 兜底）。
      try {
        if (await tmp.exists()) {
          await tmp.delete();
        }
      } catch (_) {
        // 临时文件删不掉不影响把原始错误抛给上层。
      }
      rethrow;
    }
    return relative;
  }

  /// 源文件是否在应用自己的缓存目录里（是的话可以直接移动）。
  Future<bool> _isInAppCache(String path) async {
    final Directory? configured = _cacheDirectory;
    final Directory cache;
    if (configured != null) {
      cache = configured;
    } else {
      try {
        cache = await getTemporaryDirectory();
      } catch (_) {
        // 拿不到缓存目录（没有 path_provider、绑定未初始化）：一律按拷贝处理。
        return false;
      }
    }
    return p.isWithin(cache.path, path);
  }

  static const int _copyChunkSize = 1024 * 1024;

  /// 分块流式拷贝：内存里始终只有 1 MB，2 GB 的视频也不会把内存打满。
  Future<void> _copyWithProgress(
    File source,
    File target, {
    required int total,
    void Function(int copied, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final RandomAccessFile input = await source.open();
    try {
      final RandomAccessFile output = await target.open(mode: FileMode.write);
      try {
        var copied = 0;
        onProgress?.call(0, total);
        while (copied < total) {
          if (isCancelled?.call() ?? false) {
            throw const AttachmentImportCancelled();
          }
          final Uint8List chunk = await input.read(_copyChunkSize);
          if (chunk.isEmpty) {
            break;
          }
          await output.writeFrom(chunk);
          copied += chunk.length;
          onProgress?.call(copied, total);
        }
        await output.flush();
      } finally {
        await output.close();
      }
    } finally {
      await input.close();
    }
  }



  /// 取正文第一行做回收站标题（去掉标题符号/列表符号，截断到 60 字）。
  static String _firstLine(String body) {
    for (final rawLine in body.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) {
        continue;
      }
      final cleaned = line
          .replaceFirst(RegExp(r'^#{1,6}\s*'), '')
          .replaceFirst(RegExp(r'^[-*+]\s+'), '');
      return cleaned.length > 60 ? '${cleaned.substring(0, 60)}…' : cleaned;
    }
    return '';
  }

  Future<void> _copyTree(Directory source, Directory destination) async {
    await destination.create(recursive: true);
    await for (final entity in source.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (entity is Directory) {
        await _copyTree(entity, Directory(p.join(destination.path, name)));
      } else if (entity is File) {
        if (entity.path.endsWith('.tmp')) {
          continue;
        }
        await entity.copy(p.join(destination.path, name));
      }
    }
  }

  Future<NoteSettings> loadSettings() async {
    try {
      if (!await settingsFile.exists()) {
        return const NoteSettings();
      }
      final raw = await settingsFile.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return const NoteSettings();
      }
      return NoteSettings.fromJson(decoded);
    } catch (_) {
      // 配置文件坏掉不该拦住用户看笔记。
      return const NoteSettings();
    }
  }

  Future<void> saveSettings(NoteSettings settings) async {
    final tmp = File('${settingsFile.path}.tmp');
    await tmp.writeAsString(jsonEncode(settings.toJson()), flush: true);
    await tmp.rename(settingsFile.path);
  }

  /// 读取一条笔记的明文正文（锁定笔记会先解密）。
  ///
  /// 调用方必须先完成身份验证；解密失败抛异常，由界面提示。
  Future<String> readNoteBody(Note note) async {
    if (!note.locked) {
      return note.body;
    }
    final envelope = await readLockedEnvelope(note.id);
    if (envelope == null) {
      // 历史数据：标记了 locked 但正文尚未加密，按明文返回。
      return note.body;
    }
    return _security.openText(envelope);
  }

  /// 读取锁定笔记的密文正文（`XIAOJI-LOCK-1:` 之后的部分）。
  ///
  /// 内存里的 Note.body 对锁定笔记是空串（见 [loadNotes]），
  /// 真正要解密时再按 id 回磁盘取密文，避免列表/搜索阶段碰明文。
  Future<String?> readLockedEnvelope(String noteId) async {
    for (final note in await _locateNoteFiles(noteId)) {
      final raw = await note.readAsString();
      final decoded = Note.decode(
        raw,
        fallbackId: p.basenameWithoutExtension(note.path),
      );
      if (decoded == null || !decoded.locked) {
        continue;
      }
      if (decoded.body.startsWith(Note.lockEnvelopePrefix)) {
        return decoded.body.substring(Note.lockEnvelopePrefix.length);
      }
    }
    return null;
  }

  /// 按 id 找到笔记文件（按年月分目录，需要扫一遍）。
  Future<List<File>> _locateNoteFiles(String noteId) async {
    final result = <File>[];
    if (!await notesDir.exists()) {
      return result;
    }
    await for (final entity
        in notesDir.list(recursive: true, followLinks: false)) {
      if (entity is File &&
          p.basenameWithoutExtension(entity.path) == noteId &&
          entity.path.toLowerCase().endsWith('.md')) {
        result.add(entity);
      }
    }
    return result;
  }

  /// 把某条笔记已有的历史版本统一成当前锁定状态。
  ///
  /// - 锁定笔记：明文版本加密成 `XIAOJI-LOCK-1:` 信封（加密失败的版本
  ///   直接删除，绝不在锁定笔记名下留明文）；
  /// - 未锁定笔记：密文版本解密回明文（解密失败保留原样，预览/恢复
  ///   会给出提示而不是显示乱码）。
  ///
  /// 返回发生转换的版本数量。锁定状态切换（锁定 / 取消锁定）时由
  /// [saveNote] 调用，启动维护也会兜底清理旧版本遗留的混合状态。
  Future<int> syncVersionsLockState(String noteId, {required bool locked}) async {
    final Directory directory = versionDirectoryOf(noteId);
    if (!await directory.exists()) {
      return 0;
    }
    var converted = 0;
    final List<FileSystemEntity> entities = await directory.list().toList();
    for (final FileSystemEntity entity in entities) {
      if (entity is! File ||
          !entity.path.toLowerCase().endsWith('.md') ||
          entity.path.endsWith('.tmp')) {
        continue;
      }
      try {
        final Note? version = Note.decode(
          await entity.readAsString(),
          fallbackId: noteId,
        );
        if (version == null) {
          continue;
        }
        final bool isCipher = version.body.startsWith(Note.lockEnvelopePrefix);
        if (version.locked == locked && locked == isCipher) {
          continue;
        }
        final Note next;
        if (locked) {
          if (isCipher) {
            next = version.copyWith(locked: true);
          } else {
            final String sealed = await _security.sealText(version.body);
            next = version.copyWith(
              locked: true,
              body: '${Note.lockEnvelopePrefix}$sealed',
            );
          }
        } else {
          if (!isCipher) {
            next = version.copyWith(locked: false, title: '');
          } else {
            final String plain = await _security.openText(
              version.body.substring(Note.lockEnvelopePrefix.length),
            );
            next = version.copyWith(locked: false, title: '', body: plain);
          }
        }
        final File tmp = File('${entity.path}.${_tmpSeq++}.tmp');
        await tmp.writeAsString(next.encode(), flush: true);
        await tmp.rename(entity.path);
        converted += 1;
      } catch (_) {
        // 锁定场景下转不了密的版本必须删掉，不能留明文。
        if (locked) {
          try {
            await entity.delete();
          } catch (_) {
            // 删不掉交给启动维护继续处理。
          }
        }
      }
    }
    return converted;
  }

  /// 读取历史版本并还原成可直接预览的明文。
  ///
  /// 锁定时留下的密文快照会在这里解密；解不开（密钥失效 / 文件损坏）
  /// 返回 null，由界面提示「无法读取」，绝不把密文当正文渲染成乱码。
  Future<Note?> readVersionPlain(NoteVersion version) async {
    final String noteId = p.basename(version.file.parent.path);
    final Note? decoded = Note.decode(
      await version.file.readAsString(),
      fallbackId: noteId,
    );
    if (decoded == null) {
      return null;
    }
    if (!decoded.body.startsWith(Note.lockEnvelopePrefix)) {
      return decoded;
    }
    try {
      final String plain = await _security.openText(
        decoded.body.substring(Note.lockEnvelopePrefix.length),
      );
      return decoded.copyWith(body: plain, locked: false);
    } catch (_) {
      return null;
    }
  }

  /// 写回锁定笔记的密文正文（保持 frontmatter 中的 locked: true）。
  Future<void> saveLockedEnvelope(Note note, String envelope) async {
    await saveNote(note.copyWith(
      locked: true,
      body: '${Note.lockEnvelopePrefix}$envelope',
    ));
  }

  // ---------------------------------------------------------------------------
  // 存储占用
  // ---------------------------------------------------------------------------

  /// 各分类的磁盘占用（字节）。统计失败按 0 处理，不影响页面展示。
  Future<StorageUsage> measureStorage() async {
    return StorageUsage(
      notes: await _directorySize(notesDir),
      assets: await _directorySize(assetsDir),
      trash: await _directorySize(trashDir),
      versions: await _directorySize(versionsDir),
      backups: await _directorySize(backupsDir),
      index: await _directorySize(Directory(p.join(root.path, 'index'))),
    );
  }

  Future<int> _directorySize(Directory directory) async {
    if (!await directory.exists()) {
      return 0;
    }
    var total = 0;
    try {
      await for (final entity
          in directory.list(recursive: true, followLinks: false)) {
        if (entity is! File) {
          continue;
        }
        try {
          total += await entity.length();
        } catch (_) {
          // 单个文件读不到大小（并发删除等）就跳过。
        }
      }
    } catch (_) {
      // 目录被并发删除：按已统计到的为准。
    }
    return total;
  }

  /// 正文里对附件的引用：`assets/<noteId>/<文件名>`。
  ///
  /// 同时覆盖 Markdown（`![](assets/…)`）、HTML（`<img src="assets/…">`）
  /// 和裸链接；文件名允许中文、空格（百分号编码）与常见符号。
  static final RegExp _assetReferencePattern = RegExp(
    r'''assets/[A-Za-z0-9._-]+/[^\s()\[\]<>"'`]+''',
  );

  /// 清理没有被任何笔记（含历史版本）引用的附件文件。
  ///
  /// 保护规则（宁可少删，不可错删）：
  ///  - **锁定笔记整目录跳过**：正文是密文，解析不出引用；
  ///  - 历史版本里引用的图片算「在用」，否则恢复旧版本会裂图；
  ///  - 回收站目录不参与（删除时附件已整体搬过去，还能恢复）；
  ///  - 只删 `assets/` 下一层的普通文件，不跟随符号链接。
  Future<OrphanCleanupResult> cleanUnusedAssets() async {
    if (!await assetsDir.exists()) {
      return const OrphanCleanupResult(files: 0, bytes: 0, lockedSkipped: 0);
    }
    final referenced = <String>{};
    final lockedIds = <String>{};
    final bool notesScanned =
        await _collectAssetReferences(notesDir, referenced, lockedIds);
    final bool versionsScanned =
        await _collectAssetReferences(versionsDir, referenced, lockedIds);
    if (!notesScanned || !versionsScanned) {
      // 有一次扫描不完整就无法判断「谁没被引用」，宁可这次不清。
      return const OrphanCleanupResult(files: 0, bytes: 0, lockedSkipped: 0);
    }

    var files = 0;
    var bytes = 0;
    var lockedSkipped = 0;
    try {
      await for (final entity in assetsDir.list(followLinks: false)) {
        if (entity is! Directory) {
          continue;
        }
        final noteId = p.basename(entity.path);
        if (lockedIds.contains(noteId)) {
          lockedSkipped += 1;
          continue;
        }
        try {
          await for (final child in entity.list(followLinks: false)) {
            if (child is! File) {
              continue;
            }
            final relative =
                'assets/$noteId/${p.basename(child.path)}'.replaceAll('\\', '/');
            if (referenced.contains(relative)) {
              continue;
            }
            var size = 0;
            try {
              size = await child.length();
            } catch (_) {
              // 拿不到大小也要删，只是统计不到字节数。
            }
            try {
              await child.delete();
              files += 1;
              bytes += size;
            } catch (_) {
              // 单个文件删不掉（占用中）就留到下次。
            }
          }
          // 目录空了顺手删掉，避免 assets/ 下堆一排空目录。
          final rest = await entity.list(followLinks: false).toList();
          if (rest.isEmpty) {
            try {
              await entity.delete();
            } catch (_) {
              // 忽略：下次清理再试。
            }
          }
        } catch (_) {
          // 单个笔记目录异常不影响其它目录。
        }
      }
    } catch (_) {
      // 目录被并发删除等异常：返回已清理的部分。
    }
    return OrphanCleanupResult(
      files: files,
      bytes: bytes,
      lockedSkipped: lockedSkipped,
    );
  }

  /// 扫描 [directory] 下所有 `.md`，把附件引用与锁定笔记 id 收集起来。
  ///
  /// 返回 false 表示扫描不完整（目录不可读 / 某个文件读不出来），
  /// 调用方必须放弃这次清理 —— 少删一次没有代价，错删无法挽回。
  Future<bool> _collectAssetReferences(
    Directory directory,
    Set<String> referenced,
    Set<String> lockedIds,
  ) async {
    if (!await directory.exists()) {
      return true;
    }
    try {
      await for (final entity
          in directory.list(recursive: true, followLinks: false)) {
        if (entity is! File ||
            !entity.path.toLowerCase().endsWith('.md')) {
          continue;
        }
        final String raw;
        try {
          raw = await entity.readAsString();
        } catch (_) {
          return false;
        }
        final Note? note = Note.decode(
          raw,
          fallbackId: p.basenameWithoutExtension(entity.path),
        );
        if (note == null) {
          // 解析不出 frontmatter 的文件可能是被手改坏的正文，
          // 里面仍可能有引用：无法确认就放弃清理。
          return false;
        }
        if (note.locked || note.body.startsWith(Note.lockEnvelopePrefix)) {
          lockedIds.add(note.id);
          continue;
        }
        for (final match in _assetReferencePattern.allMatches(note.body)) {
          referenced.add(_normalizeAssetReference(match.group(0)!));
        }
      }
    } catch (_) {
      return false;
    }
    return true;
  }

  /// 百分号解码 + 去掉 `?query`/`#fragment`，统一成正斜杠的相对路径。
  String _normalizeAssetReference(String raw) {
    var value = raw.replaceAll('\\', '/');
    final cut = value.indexOf(RegExp(r'[?#]'));
    if (cut >= 0) {
      value = value.substring(0, cut);
    }
    try {
      value = Uri.decodeComponent(value);
    } catch (_) {
      // 非法百分号编码：保留原样。
    }
    return value;
  }

  // ---------------------------------------------------------------------------
  // 导入外部 Markdown
  // ---------------------------------------------------------------------------

  /// 单个导入文件的上限：防止误选超大文件把内存打满。
  static const int _maxImportFileBytes = 10 * 1024 * 1024;

  /// 一次最多导入的文件数：避免用户选中整个代码仓库后卡死。
  static const int _maxImportFiles = 200;

  /// 导入外部 `.md` 文件。
  ///
  /// - 带 frontmatter 的按原 id/时间/标签导入；
  /// - 不带 frontmatter 的整篇当正文，新建一条；
  /// - id 冲突时换一个新 id（保留原创建时间），不覆盖已有笔记；
  /// - 外来 `locked: true` 无法用本机密钥解密，跳过并计数；
  /// - `.md` 里指向外部图片的相对路径不会自动搬运（提示里说明）。
  Future<MarkdownImportResult> importMarkdownFiles(
    Iterable<String> paths,
  ) async {
    final List<String> candidates = paths.take(_maxImportFiles).toList();
    final Set<String> existingIds = <String>{};
    for (final file in await _listNoteFiles()) {
      existingIds.add(p.basenameWithoutExtension(file.path));
    }
    var imported = 0;
    var skipped = 0;
    var renamed = 0;
    for (final path in candidates) {
      final File file = File(path);
      String raw;
      try {
        if (!await file.exists() || await file.length() > _maxImportFileBytes) {
          skipped += 1;
          continue;
        }
        raw = await file.readAsString();
      } catch (_) {
        skipped += 1;
        continue;
      }
      if (raw.startsWith('\uFEFF')) {
        raw = raw.substring(1);
      }
      Note? note = Note.decode(
        raw,
        fallbackId: p.basenameWithoutExtension(file.path),
      );
      if (note == null) {
        final DateTime now = DateTime.now();
        note = Note(
          id: Note.generateId(now),
          created: now,
          updated: now,
          body: raw,
        );
      }
      if (note.locked ||
          note.body.startsWith(Note.lockEnvelopePrefix)) {
        // 别的设备加密的正文在本机解不开，导进来只会是一条「打不开」。
        skipped += 1;
        continue;
      }
      if (existingIds.contains(note.id)) {
        var id = Note.generateId(note.updated);
        while (existingIds.contains(id)) {
          id = Note.generateId(note.updated);
        }
        note = note.copyWith(id: id);
        renamed += 1;
      }
      try {
        await saveNote(note, keepHistory: false);
        existingIds.add(note.id);
        imported += 1;
      } catch (_) {
        skipped += 1;
      }
    }
    return MarkdownImportResult(
      imported: imported,
      skipped: skipped,
      renamed: renamed,
    );
  }

  Future<List<File>> _listNoteFiles() async {
    final result = <File>[];
    if (!await notesDir.exists()) {
      return result;
    }
    await for (final entity
        in notesDir.list(recursive: true, followLinks: false)) {
      if (entity is File && entity.path.toLowerCase().endsWith('.md')) {
        result.add(entity);
      }
    }
    return result;
  }
}

/// 存储占用（字节）。
class StorageUsage {
  const StorageUsage({
    this.notes = 0,
    this.assets = 0,
    this.trash = 0,
    this.versions = 0,
    this.backups = 0,
    this.index = 0,
  });

  final int notes;
  final int assets;
  final int trash;
  final int versions;
  final int backups;
  final int index;

  int get total => notes + assets + trash + versions + backups + index;
}

/// 未使用附件清理结果。
class OrphanCleanupResult {
  const OrphanCleanupResult({
    required this.files,
    required this.bytes,
    required this.lockedSkipped,
  });

  /// 删除的文件数与释放的字节数。
  final int files;
  final int bytes;

  /// 因为无法解析引用而整体跳过的锁定笔记目录数。
  final int lockedSkipped;

  bool get isEmpty => files == 0;
}

/// 外部 Markdown 导入结果。
class MarkdownImportResult {
  const MarkdownImportResult({
    required this.imported,
    required this.skipped,
    required this.renamed,
  });

  final int imported;
  final int skipped;

  /// 因 id 冲突而换了新 id 的条数。
  final int renamed;

  bool get isEmpty => imported == 0;
}

/// 一个历史版本（磁盘上的一个快照文件）。
class NoteVersion {
  const NoteVersion({
    required this.file,
    required this.time,
    required this.size,
  });

  final File file;
  final DateTime time;
  final int size;

  String get name => p.basename(file.path);
}

/// 回收站里的一条笔记。
class TrashedNote {
  const TrashedNote({
    required this.id,
    required this.directory,
    required this.deletedAt,
    this.tags = const <String>[],
    this.hasAssets = false,
    this.legacyFile = false,
    this.title = '',
    this.locked = false,
  });

  final String id;

  /// 目录（新结构）或单个 .md 文件（旧结构）。
  final FileSystemEntity directory;
  final DateTime deletedAt;
  final List<String> tags;
  final bool hasAssets;

  /// 首行摘要（锁定笔记为空，界面显示「已锁定」）。
  final String title;

  /// 删除时是否处于锁定状态。
  final bool locked;

  /// 旧版遗留：`trash/<id>.md` 平铺文件，附件已丢失。
  final bool legacyFile;

  /// 是否已超过保留期（默认 30 天）。
  bool isExpired({Duration retention = const Duration(days: 30)}) =>
      DateTime.now().difference(deletedAt) > retention;
}

