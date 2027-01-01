import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:path/path.dart' as p;

import '../util/backup_crypto.dart';
import '../util/date_format.dart';
import '../util/native_zip.dart';
import 'backup_archive.dart';
import 'backup_models.dart';
import 'backup_restore.dart';
import 'note_store.dart';

export 'backup_models.dart';

/// 备份/导出/恢复/清单/清理入口。
///
/// 从 [NoteStore] 拆出来单独成类：笔记的读写、历史版本、回收站和附件导入
/// 属于「日常存储」，而这里全部是「把整库搬进/搬出一个 zip」，两者关注的
/// 失败模式（空间、大文件、隐私）完全不同，放在一起会让 NoteStore 越来越
/// 难读。
///
/// 实现按职责分在三个文件：
///  - [BackupArchive]：归档格式、摘要、导出包生成；
///  - [BackupRestore]：整库恢复事务与中断回滚；
///  - 本文件：备份创建、空间轮换、保留策略、自动/外置备份与临时文件清理。
///
/// 文件格式与目录布局保持不变，旧备份包仍可恢复。
class BackupService {
  BackupService(this._store);

  final NoteStore _store;

  late final BackupArchive _archive = BackupArchive(_store);

  late final BackupRestore _restore = BackupRestore(
    _store,
    snapshot: () async {
      await createPreRestoreSnapshot();
    },
    pruneSnapshots: () async {
      try {
        await _prune(BackupKind.preRestore, BackupPolicy.preRestoreKeep);
      } on FileSystemException {
        // 已切换成功，不能因无法列出旧备份而误报恢复失败。
      }
    },
  );

  // ---------------------------------------------------------------------------
  // 打包
  // ---------------------------------------------------------------------------

  /// 生成备份文件（应用私有 `backups/`）。
  ///
  /// **包含锁定笔记的密文**：备份主要用于同机误删/误覆盖恢复，此时
  /// 设备 Keystore 密钥还在，密文能正常解开。锁定笔记的**明文导出**
  /// 仍然默认排除（见 [buildExportZipToFile]），因为导出面向换机/分享，
  /// 密钥离开本设备就失效了。
  Future<File> createBackupFile({
    required String name,
    bool allowSpaceRotation = true,
    String spaceAction = '备份',
  }) async {
    await _store.ensureDirectories();
    // 一次遍历同时拿到体积 / 笔记数 / 附件数：空间检查、manifest 与
    // 打包共用同一份统计，附件多时不必把整棵树扫三遍。
    final BackupSourceStats stats = await _archive.scanSource();
    return _createBackupFile(
      name: name,
      stats: stats,
      allowSpaceRotation: allowSpaceRotation,
      spaceAction: spaceAction,
    );
  }

  Future<File> _createBackupFile({
    required String name,
    required BackupSourceStats stats,
    bool allowSpaceRotation = true,
    String spaceAction = '备份',
  }) async {
    // 空间不够先轮换旧备份；仍不够就不开始：写一半失败既浪费时间，
    // 还会挤占日常存储。恢复前快照传 allowSpaceRotation=false：它是恢复
    // 失败后的退路，不能为了生成它先把用户选中的旧备份删掉。
    await _ensureBackupSpace(
      stats.bytes,
      allowRotation: allowSpaceRotation,
      action: spaceAction,
    );
    final file = await _uniqueBackupFile(name);
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.parent.create(recursive: true);
    final excludes = <String>[
      ...backupAlwaysExcluded,
      // settings.json 里有应用锁 PIN 的哈希与盐，且恢复从不回写设置；
      // 应用内备份既不恢复它，也不该把它带进 zip（导出走脱敏副本）。
      'settings.json',
      // 旧版本留下的明文导出目录：不该被备份打包带出去。
      ...await _archive.legacyExportDirs(),
    ];
    File? manifestFile;
    try {
      final String manifest = await BackupArchive.manifestJson(
        kind: _backupKindName(name),
        noteCount: stats.noteCount,
        assetCount: stats.assetCount,
      );
      manifestFile = await _archive.createTempFile('manifest.json');
      await manifestFile.writeAsString(manifest, flush: true);
      try {
        await zipNotesToFile(
          sourceRoot: _store.root.path,
          targetPath: tmp.path,
          excludes: excludes,
          overrides: <String, String>{'manifest.json': manifestFile.path},
        );
        await tmp.rename(file.path);
      } on MissingPluginException {
        // 内存版只读磁盘文件，锁定笔记写进去的仍是密文。
        final bytes = await _archive.buildExportZip(manifestJson: manifest);
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(file.path);
      }
    } catch (error) {
      // 压缩失败不能留下半截 `.tmp`（虽然列表过滤 .zip，但会白白占磁盘）。
      try {
        if (await tmp.exists()) {
          await tmp.delete();
        }
      } catch (_) {
        // 删不掉也不影响把原始错误抛给上层。
      }
      rethrow;
    } finally {
      try {
        if (manifestFile != null && await manifestFile.exists()) {
          await manifestFile.delete();
        }
      } catch (_) {
        // 摘要临时文件删不掉由 cleanTempDir 兜底。
      }
    }
    // 手动备份不设上限会一直堆，磁盘写满后连笔记都存不下。
    // auto-* 与 pre-restore-* 由各自流程单独清理。
    if (p.basename(file.path).startsWith(BackupKind.manual.prefix)) {
      await _prune(BackupKind.manual, BackupPolicy.manualKeep);
    }
    return file;
  }

  /// 剩余空间放不下一份备份时抛出，提示里带上需要多少、还剩多少。
  ///
  /// 备份不排除任何附件（恢复是附件目录整体替换，备份里少一个文件就会
  /// 在恢复时删掉本地那份），所以必须提前判断。
  ///
  /// 空间不够时先轮换旧备份再重新判断：大附件用户的多份全量备份很容易
  /// 把磁盘占满，直接报错会让他们永远备份不了。
  Future<void> _ensureBackupSpace(
    int needed, {
    bool allowRotation = true,
    String action = '备份',
  }) async {
    final int? free = await freeBytes(_store.root.path);
    // 拿不到剩余空间（非 Android、通道不可用）：不拦，交给写入失败处理。
    if (free == null || free <= 0) {
      return;
    }
    if (needed + BackupPolicy.spaceReserve <= free) {
      return;
    }
    if (allowRotation) {
      await _rotateBackupsForSpace(needed);
    }
    final int? after = await freeBytes(_store.root.path);
    if (after == null || after <= 0) {
      return;
    }
    if (needed + BackupPolicy.spaceReserve > after) {
      throw BackupSpaceException(
        neededBytes: needed,
        freeBytes: after,
        action: action,
      );
    }
  }

  /// 空间不足时腾地方：按「自动 → 恢复前快照 → 手动」从旧到新删，
  /// 但每类保留最低份数（手动备份是用户主动留的，多留一份）。
  Future<void> _rotateBackupsForSpace(int needed) async {
    for (final MapEntry<BackupKind, int> rule
        in BackupPolicy.spaceRotateMinKeep.entries) {
      final List<File> files = await _backupFilesFor(rule.key);
      var remaining = files.length;
      // files 按修改时间倒序，从最旧的开始删。
      for (var index = files.length - 1; index >= 0; index--) {
        final int? free = await freeBytes(_store.root.path);
        if (free == null || free <= 0) {
          return;
        }
        if (needed + BackupPolicy.spaceReserve <= free) {
          return;
        }
        if (remaining <= rule.value) {
          break;
        }
        try {
          await files[index].delete();
          remaining -= 1;
        } catch (_) {
          // 某个文件删不掉（被占用等）就试下一份；
          // 删不掉的文件仍然占空间，由最终的空间检查兜底。
        }
      }
    }
  }

  /// 备份包会装进去的文件总大小（排除规则与 [createBackupFile] 一致）。
  ///
  /// 设置页用它展示「预计备份包大小」：附件多的用户能提前知道为什么慢、
  /// 为什么提示空间不足。
  Future<int> backupSourceBytes() => _archive.sourceBytes();

  /// 导出的临时 zip（写进 `<root>/tmp`，保存到用户位置后由调用方删除）。
  Future<File> createTempExportFile(String name) => _archive.createTempFile(name);

  /// 恢复前快照：恢复是整库替换语义，先留一份可完整回滚的当前数据。
  ///
  /// 生成快照时禁止空间轮换：用户可能正准备恢复某份旧的手动备份，
  /// 不能为了腾地方先把那份备份删掉；空间不够就直接失败，什么都不动。
  Future<File> createPreRestoreSnapshot() async {
    final stamp = formatExportStamp(DateTime.now());
    return createBackupFile(
      name: 'pre-restore-$stamp.zip',
      allowSpaceRotation: false,
      spaceAction: '生成恢复前快照',
    );
  }

  /// 距上次备份超过 [BackupPolicy.autoInterval] 时生成一份自动备份。
  ///
  /// 不按「自然日」判断：手机 App 可能几天不冷启动，按日期会导致连续多天
  /// 没有备份。且只在启动/回到前台时调用（见 `NoteRepository.runMaintenance`）。
  ///
  /// 返回新建的备份文件；间隔未到、或数据自上次自动备份后没有任何变化时
  /// 返回 null。失败时不吞异常，由上层记录状态（设置页显示「上次备份失败」）。
  ///
  /// [minimumInterval] 默认 [BackupPolicy.autoInterval]，测试里可传
  /// `Duration.zero` 直接验证「无变化跳过」的判断。
  Future<File?> ensureAutoBackup({
    int keep = BackupPolicy.autoKeep,
    Duration minimumInterval = BackupPolicy.autoInterval,
  }) async {
    final DateTime? last = await lastBackupTime();
    if (last != null && DateTime.now().difference(last) < minimumInterval) {
      return null;
    }
    final BackupSourceStats stats = await _archive.scanSource();
    // 没变化就不再生成新的一份：大附件用户每天一份全量备份，
    // 很快会把手机塞满；上一份 auto 备份已经完整覆盖当前数据。
    final File? newestAuto = await _newestBackup(BackupKind.auto);
    if (newestAuto != null && stats.latestModified != null) {
      final DateTime backedUpAt = await newestAuto.lastModified();
      if (!stats.latestModified!.isAfter(backedUpAt)) {
        return null;
      }
    }
    final String stamp = formatExportStamp(DateTime.now());
    final File created = await _createBackupFile(
      name: '${BackupKind.auto.prefix}$stamp.zip',
      stats: stats,
    );
    await _prune(BackupKind.auto, keep);
    return created;
  }

  /// 把导出包写进用户授权的 SAF 目录（外置备份）。
  ///
  /// 解决「应用私有目录 + 私有备份同归于尽」的问题：手机丢失/刷机时，
  /// 用户选的文件夹（SD 卡、其他 App 目录、网盘同步目录）里还有一份。
  ///
  /// 语义与「导出全部」的默认一致：**不含锁定笔记的明文**（密文换机也解不开），
  /// 也不含回收站与旧备份。
  ///
  /// [lastAt] 是上次成功时间：不足 [BackupPolicy.externalInterval] 直接跳过
  /// （[force] 为 true 时忽略）。返回本次备份时间；跳过时返回 null。
  ///
  /// 传了 [password] 时先打包再加密成 `.xiaoji`：外置目录可能被网盘同步，
  /// 口令加密能避免「备份里出现可读内容」。
  Future<DateTime?> ensureExternalBackup({
    required String treeUri,
    DateTime? lastAt,
    int keep = BackupPolicy.externalKeep,
    bool force = false,
    String? password,
  }) async {
    final DateTime now = DateTime.now();
    if (!force &&
        lastAt != null &&
        now.difference(lastAt) < BackupPolicy.externalInterval) {
      return null;
    }
    final stamp =
        '${formatExportStamp(now)}-${now.second.toString().padLeft(2, '0')}';
    await _writeExport(
      'xiaoji-$stamp',
      password: password,
      save: (path, name) => writeFileToTree(
        treeUri: treeUri,
        sourcePath: path,
        fileName: name,
        keep: keep,
      ),
    );
    return now;
  }

  Future<String?> exportToFile({required bool includeLocked, String? password}) {
    return _writeExport(
      'xiaoji-export-${formatExportStamp(DateTime.now())}',
      includeLocked: includeLocked,
      password: password,
      save: (path, name) => saveFileToUser(
        sourcePath: path,
        fileName: name,
        mimeType: password == null ? null : 'application/octet-stream',
      ),
    );
  }

  // 手动导出和文件夹备份只有目的地不同，打包、口令加密和清理只做一遍。
  Future<String?> _writeExport(
    String baseName, {
    bool includeLocked = false,
    String? password,
    required Future<String?> Function(String path, String name) save,
  }) async {
    final zip = await createTempExportFile('$baseName.zip');
    final encrypted = File(p.setExtension(zip.path, encryptedBackupExtension));
    try {
      await _archive.buildExportZipToFile(
        zip.path,
        includeLocked: includeLocked,
        encrypt: password != null,
      );
      if (password == null) {
        return await save(zip.path, p.basename(zip.path));
      }
      await encryptBackupFile(
        sourcePath: zip.path,
        targetPath: encrypted.path,
        password: password,
      );
      return await save(encrypted.path, p.basename(encrypted.path));
    } finally {
      for (final file in [zip, if (password != null) encrypted]) {
        try {
          if (await file.exists()) await file.delete();
        } on FileSystemException {
          // 残留文件由启动维护清理。
        }
      }
    }
  }

  /// 备份文件名去重：同一分钟内点两次「立即备份」不能互相覆盖。
  Future<File> _uniqueBackupFile(String name) async {
    final base = p.basenameWithoutExtension(name);
    final extension = p.extension(name);
    var candidate = File(p.join(_store.backupsDir.path, name));
    var index = 2;
    while (await candidate.exists()) {
      candidate =
          File(p.join(_store.backupsDir.path, '$base-$index$extension'));
      index += 1;
    }
    return candidate;
  }

  // ---------------------------------------------------------------------------
  // 备份摘要（manifest.json）
  // ---------------------------------------------------------------------------

  /// 备份文件名 → 来源（写进 manifest，恢复前供用户核对）。
  static String _backupKindName(String fileName) {
    final String base = p.basename(fileName).toLowerCase();
    if (base.startsWith(BackupKind.auto.prefix)) {
      return 'auto';
    }
    if (base.startsWith(BackupKind.preRestore.prefix)) {
      return 'pre-restore';
    }
    if (base.startsWith(BackupKind.manual.prefix)) {
      return 'manual';
    }
    if (base.startsWith('xiaoji-export')) {
      return 'export';
    }
    return 'backup';
  }

  /// 读取备份包摘要（不解压内容）。旧包没有 manifest 时回退到条目扫描。
  Future<BackupSummary> inspectBackupFile(String path) => _archive.inspect(path);

  // ---------------------------------------------------------------------------
  // 备份清单与清理
  // ---------------------------------------------------------------------------

  /// 列出应用私有目录里的备份（按修改时间倒序，最多 [limit] 份）。
  ///
  /// 「从备份恢复」要能选到这些文件：私有目录在系统文件管理器里看不到，
  /// 只靠「选择文件」等于永远恢复不了自动/立即备份。
  ///
  /// 默认上限覆盖全部保留策略（auto 2 + manual 3 + pre-restore 3 = 8），
  /// 否则恢复弹层显示的「共 N 份 / 总占用」会少算。
  Future<List<BackupEntry>> listBackups({int limit = 10}) async {
    final List<_BackupFile> files = await _listBackupFiles();
    return files
        .take(limit)
        .map((_BackupFile item) => BackupEntry(
              file: item.file,
              time: item.time,
              size: item.size,
              kind: BackupKind.ofName(p.basename(item.file.path)),
            ))
        .toList();
  }

  /// 最近一次备份时间（auto / manual / pre-restore 都算），设置页展示用。
  Future<DateTime?> lastBackupTime() async {
    final List<_BackupFile> files = await _listBackupFiles();
    return files.isEmpty ? null : files.first.time;
  }

  /// 列出 backups 目录里的备份，按修改时间倒序（最新在前）。
  ///
  /// [prefix] 用于按来源过滤；列表 / 最新时间 / 清理共用一个实现，
  /// 不再各扫一遍目录。
  Future<List<_BackupFile>> _listBackupFiles({String? prefix}) async {
    final Directory dir = _store.backupsDir;
    if (!await dir.exists()) {
      return const <_BackupFile>[];
    }
    final files = <_BackupFile>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File || !entity.path.toLowerCase().endsWith('.zip')) {
        continue;
      }
      if (prefix != null && !p.basename(entity.path).startsWith(prefix)) {
        continue;
      }
      DateTime time;
      int size = 0;
      try {
        // 一次 stat 同时拿修改时间与体积：列表要显示「这份占多大」，
        // 用户才知道该不该清理旧备份。
        final FileStat stat = await entity.stat();
        time = stat.modified;
        size = stat.size;
      } catch (_) {
        time = DateTime.fromMillisecondsSinceEpoch(0);
      }
      files.add(_BackupFile(entity, time, size));
    }
    files.sort((_BackupFile a, _BackupFile b) {
      final int byTime = b.time.compareTo(a.time);
      // mtime 相同（同一秒内连续备份）时用文件名兜底，保证顺序稳定。
      return byTime != 0 ? byTime : b.file.path.compareTo(a.file.path);
    });
    return files;
  }

  Future<List<File>> _backupFilesFor(BackupKind kind) async {
    final List<_BackupFile> files =
        await _listBackupFiles(prefix: kind.prefix);
    return files.map((_BackupFile item) => item.file).toList();
  }

  Future<File?> _newestBackup(BackupKind kind) async {
    final List<File> files = await _backupFilesFor(kind);
    return files.isEmpty ? null : files.first;
  }

  /// 只保留最近 [keep] 份该来源的备份。
  Future<void> _prune(BackupKind kind, int keep) async {
    final List<File> files = await _backupFilesFor(kind);
    // files 按修改时间倒序，从最旧的开始删。
    for (var i = keep; i < files.length; i++) {
      try {
        await files[i].delete();
      } catch (error) {
        // 删不掉的旧备份留着占空间，但不能让本次备份显示为失败。
        debugPrint('清理旧备份失败（${p.basename(files[i].path)}）：$error');
      }
    }
  }

  /// 清理导出/恢复临时目录里的残留文件。
  ///
  /// 正常情况下导出结束会自己删；进程恰好在写盘瞬间被杀时才会留下
  /// 明文/zip 副本（可能含解密后的锁定笔记）。进入维护时已确认没有
  /// 正在进行的导出/恢复（[NoteRepository.backupBusy]），所以 `tmp/` 里的
  /// 文件与 `restore-*` 目录一律立即删除，不再等 1 小时 —— 明文多留一秒
  /// 都是风险。其它目录仍按 1 小时门槛清理。
  Future<void> cleanTempDir() async {
    final DateTime now = DateTime.now();
    final Directory directory = Directory(p.join(_store.root.path, 'tmp'));
    if (await directory.exists()) {
      try {
        await for (final entity in directory.list(followLinks: false)) {
          final String name = p.basename(entity.path);
          if (entity is File ||
              (entity is Directory && name.startsWith('restore-'))) {
            await _deleteNow(entity);
          } else {
            await _deleteIfOlderThan(entity, now, const Duration(hours: 1));
          }
        }
      } catch (_) {
        // 目录被并发删除等异常：忽略，下次启动再清。
      }
    }
    // 正文与附件目录里的 `.tmp`：保存、导入附件的原子写在进程被杀后会留下
    // 残留。只清一小时前的，正在进行的写入不受影响。
    for (final Directory dir
        in <Directory>[_store.notesDir, _store.assetsDir]) {
      try {
        if (!await dir.exists()) {
          continue;
        }
        await for (final entity
            in dir.list(recursive: true, followLinks: false)) {
          if (entity is File && entity.path.endsWith('.tmp')) {
            await _deleteIfOlderThan(entity, now, const Duration(hours: 1));
          }
        }
      } catch (_) {
        // 同上：单个目录读不了不影响其它清理。
      }
    }
  }

  Future<void> _deleteIfOlderThan(
    FileSystemEntity entity,
    DateTime now,
    Duration age,
  ) async {
    try {
      final DateTime modified = (await entity.stat()).modified;
      if (now.difference(modified) < age) {
        return;
      }
      if (entity is Directory) {
        // 恢复中断后残留的 `tmp/restore-*` 是目录：不清会一直占着整份
        // 解压数据与旧附件。只删超过 1 小时的，进行中的恢复不受影响。
        await entity.delete(recursive: true);
      } else if (entity is File) {
        await entity.delete();
      }
    } catch (_) {
      // 单个残留文件删不掉不影响其它文件。
    }
  }

  /// 立即删除（不检查修改时间）：只用于确认没有在途操作时的瞬时产物。
  Future<void> _deleteNow(FileSystemEntity entity) async {
    try {
      if (entity is Directory) {
        await entity.delete(recursive: true);
      } else if (entity is File) {
        await entity.delete();
      }
    } catch (_) {
      // 单个残留删不掉不影响其它文件。
    }
  }

  // ---------------------------------------------------------------------------
  // 恢复
  // ---------------------------------------------------------------------------

  /// 用备份 zip 的字节整库恢复（临时文件/内存版）。
  Future<(int, int)> restoreFromZip(Uint8List bytes) =>
      _restore.restoreFromZip(bytes);

  /// 用备份 zip 文件整库恢复（原生流式解压优先）。
  Future<(int, int)> restoreFromZipFile(String zipPath) =>
      _restore.restoreFromZipFile(zipPath);

  /// 启动时收尾上次被中断的恢复（见 [BackupRestore.recoverInterruptedRestore]）。
  static Future<void> recoverInterruptedRestore(Directory root) =>
      BackupRestore.recoverInterruptedRestore(root);

  // ---------------------------------------------------------------------------
  // 导出
  // ---------------------------------------------------------------------------

  /// 生成导出 zip 到指定路径（原生流式压缩）。
  ///
  /// [includeLocked] 为 false（默认）时排除锁定笔记的正文和附件。
  /// 为 true 时先把锁定正文解密写成临时明文文件，再在 zip 里替换掉密文
  /// 条目 —— 调用方必须先完成身份验证。
  ///
  /// [encrypt] 只影响 manifest 里的 `encrypted` 标记：真正的加密由调用方
  /// 在打包完成后用 `encryptBackupFile` 执行（先有 zip 才能加密）。
  Future<File> buildExportZipToFile(
    String targetPath, {
    bool includeLocked = false,
    bool encrypt = false,
  }) =>
      _archive.buildExportZipToFile(
        targetPath,
        includeLocked: includeLocked,
        encrypt: encrypt,
      );

  /// 生成包含全部笔记与附件的 zip（在后台 isolate 执行）。
  ///
  /// 仅用于原生通道不可用的桌面/测试环境与加密包兜底；Android 主通道走
  /// [buildExportZipToFile] 的流式实现，不会把整包读进内存。
  Future<Uint8List> buildExportZip({
    Set<String> excludeNoteIds = const <String>{},
    String? manifestJson,
  }) =>
      _archive.buildExportZip(
        excludeNoteIds: excludeNoteIds,
        manifestJson: manifestJson,
      );
}

/// 备份文件与它的修改时间（列表、清理共用）。
class _BackupFile {
  const _BackupFile(this.file, this.time, [this.size = 0]);

  final File file;
  final DateTime time;
  final int size;
}
