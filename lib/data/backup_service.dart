import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:path/path.dart' as p;

import '../app/copyright.dart';
import '../models/note.dart';
import '../util/app_info.dart';
import '../util/attachment_limits.dart';
import '../util/backup_crypto.dart';
import '../util/date_format.dart';
import '../util/native_zip.dart';
import 'note_store.dart';

/// 备份保留策略。
///
/// 以前份数、间隔、排除目录散落在各个方法与 UI 文案里，改一处容易漏一处；
/// 现在集中在这里，调用方只引用常量。
class BackupPolicy {
  const BackupPolicy._();

  /// 备份包内 `manifest.json` 的 schema 版本。
  static const int schemaVersion = 1;

  /// 自动备份节奏：距上次成功备份满 24 小时才重新打包（数据没变则跳过）。
  static const Duration autoInterval = Duration(hours: 24);

  /// 外置目录备份节奏：同样 24 小时。
  static const Duration externalInterval = Duration(hours: 24);

  /// 应用内自动备份保留份数。
  static const int autoKeep = 2;

  /// 手动备份保留份数。
  static const int manualKeep = 3;

  /// 恢复前快照保留份数。
  static const int preRestoreKeep = 3;

  /// 外置目录（SAF）保留份数。
  static const int externalKeep = 3;

  /// 备份之外还要给日常记笔记留的空间。
  static const int spaceReserve = 64 * 1024 * 1024;

  /// 空间不足时按这个顺序腾地方，但每类至少保留的份数。
  ///
  /// 只删到够用为止：绝不会为了新备份把唯一的历史快照也删掉。
  static const Map<BackupKind, int> spaceRotateMinKeep = <BackupKind, int>{
    BackupKind.auto: 1,
    BackupKind.preRestore: 1,
    BackupKind.manual: 2,
  };
}

/// 备份/导出/恢复/清单/清理。
///
/// 从 [NoteStore] 拆出来单独成类：笔记的读写、历史版本、回收站和附件导入
/// 属于「日常存储」，而这里全部是「把整库搬进/搬出一个 zip」，两者关注的
/// 失败模式（空间、大文件、隐私）完全不同，放在一起会让 NoteStore 越来越
/// 难读。
///
/// 文件格式与目录布局保持不变，旧备份包仍可恢复。
class BackupService {
  BackupService(this._store);

  final NoteStore _store;

  // ---------------------------------------------------------------------------
  // 打包
  // ---------------------------------------------------------------------------

  /// 打包时永远排除的目录：
  ///  - `backups/`：备份不该把旧备份再套一层（体积翻倍），而且锁定前的
  ///    旧备份里是明文，带出去等于绕过单篇锁定；
  ///  - `trash/`：已删除的笔记不该出现在导出/备份里（既是隐私面，也会
  ///    在「从备份恢复」时把删掉的笔记重新复活成正常笔记）；
  ///  - `tmp/`：临时文件，原生 zip 已跳过；
  ///  - `versions/`：历史版本是本地保险，且锁定笔记的版本可能是密文/旧明文，
  ///    不进备份也不进导出，避免体积翻倍与隐私面扩大；
  ///  - `index/`：搜索索引是派生数据，里面是正文分词后的明文，删掉会自动重建。
  static const List<String> _alwaysExcluded = <String>[
    'backups',
    'trash',
    'tmp',
    'versions',
    'index',
  ];

  /// 恢复时同样跳过这些目录（旧导出包里可能带着它们）。
  ///
  /// `export-*` 是旧版本「导出到私有目录」留下的明文副本，里面是同一批
  /// 笔记的旧快照；恢复时不该被当成独立笔记再写一遍。
  static bool _isExcludedArchivePath(String path) {
    final String first = path.split('/').first;
    if (first.startsWith('export-')) {
      return true;
    }
    for (final dir in _alwaysExcluded) {
      if (path == dir || path.startsWith('$dir/')) {
        return true;
      }
    }
    return false;
  }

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
    final _BackupSourceStats stats = await _scanBackupSource();
    return _createBackupFile(
      name: name,
      stats: stats,
      allowSpaceRotation: allowSpaceRotation,
      spaceAction: spaceAction,
    );
  }

  Future<File> _createBackupFile({
    required String name,
    required _BackupSourceStats stats,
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
      ..._alwaysExcluded,
      // settings.json 里有应用锁 PIN 的哈希与盐，且恢复从不回写设置；
      // 应用内备份既不恢复它，也不该把它带进 zip（导出走脱敏副本）。
      'settings.json',
      // 旧版本留下的明文导出目录：不该被备份打包带出去。
      ...await _legacyExportDirs(),
    ];
    File? manifestFile;
    try {
      final String manifest = await _manifestJson(
        kind: _backupKindName(name),
        noteCount: stats.noteCount,
        assetCount: stats.assetCount,
      );
      manifestFile = await createTempExportFile('manifest.json');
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
        final bytes = await buildExportZip(manifestJson: manifest);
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
  Future<int> backupSourceBytes() async => (await _scanBackupSource()).bytes;

  /// 一次遍历得到备份源统计。
  ///
  /// 体积用于空间检查，数量写进 manifest，最新修改时间用于判断自动备份
  /// 是否需要生成。文件 mtime 反映内容修改，目录 mtime 反映增删文件；
  /// 两者都要看，否则「删掉一篇笔记」会被当成没变化。
  ///
  /// [extraExcludes] 给导出用（还要排除锁定笔记的正文与附件目录），
  /// 避免导出时再单独扫一遍树。
  Future<_BackupSourceStats> _scanBackupSource({
    List<String> extraExcludes = const <String>[],
  }) async {
    var bytes = 0;
    var noteCount = 0;
    var assetCount = 0;
    DateTime? latestModified;
    final Directory root = _store.root;
    if (!await root.exists()) {
      return const _BackupSourceStats(bytes: 0, noteCount: 0, assetCount: 0);
    }
    bool excluded(String relative) =>
        relative == 'settings.json' ||
        _isExcludedArchivePath(relative) ||
        extraExcludes.any(
          (String item) =>
              relative == item || relative.startsWith('$item/'),
        );
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      final String relative =
          p.relative(entity.path, from: root.path).replaceAll('\\', '/');
      if (relative.isEmpty || excluded(relative)) {
        continue;
      }
      try {
        final FileStat stat = await entity.stat();
        if (latestModified == null || stat.modified.isAfter(latestModified)) {
          latestModified = stat.modified;
        }
        if (entity is! File) {
          continue;
        }
        if (relative.endsWith('.tmp')) {
          continue;
        }
        bytes += stat.size;
        if (relative.startsWith('assets/')) {
          assetCount += 1;
        } else if (relative.toLowerCase().endsWith('.md')) {
          noteCount += 1;
        }
      } catch (_) {
        // 遍历期间被删除或改名的条目：跳过，下次备份重新统计。
      }
    }
    return _BackupSourceStats(
      bytes: bytes,
      noteCount: noteCount,
      assetCount: assetCount,
      latestModified: latestModified,
    );
  }

  /// 导出的临时 zip（写进 `<root>/tmp`，保存到用户位置后由调用方删除）。
  Future<File> createTempExportFile(String name) async {
    final directory = Directory(p.join(_store.root.path, 'tmp'));
    await directory.create(recursive: true);
    return File(p.join(directory.path, name));
  }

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
    final _BackupSourceStats stats = await _scanBackupSource();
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
    final stamp = '${formatExportStamp(now)}-${now.second.toString().padLeft(2, '0')}';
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
      await buildExportZipToFile(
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

  /// 旧版本 `exportAll()` 留在根目录的 `export-*` 明文副本。
  ///
  /// 该方法已删除，但历史设备上可能还有残留目录；备份/导出时一并排除，
  /// 否则旧明文会被重复打包带走。
  Future<List<String>> _legacyExportDirs() async {
    final dirs = <String>[];
    try {
      await for (final entity in _store.root.list(followLinks: false)) {
        if (entity is Directory &&
            p.basename(entity.path).startsWith('export-')) {
          dirs.add(p.basename(entity.path));
        }
      }
    } catch (_) {
      // 目录读不到就等于没有残留，不影响主流程。
    }
    return dirs;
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

  Future<String> _manifestJson({
    required String kind,
    required int noteCount,
    required int assetCount,
    bool encrypted = false,
  }) async {
    String? appVersion;
    try {
      appVersion = (await loadAppInfo())?.versionName;
    } catch (_) {
      // 非 Android / 通道不可用时 manifest 里就不写版本号。
    }
    return jsonEncode(<String, Object?>{
      'schema': BackupPolicy.schemaVersion,
      'app': 'xiaoji',
      // 生成器标识：导出包的「出处」。恢复时用来识别包来源，属于功能性
      // 元数据（同时也是权属信息的一份可复核记录）。
      'generator': '$xiaojiProject/$xiaojiOwner',
      if (appVersion != null && appVersion.isNotEmpty) 'appVersion': appVersion,
      'createdAt': DateTime.now().toIso8601String(),
      'kind': kind,
      'noteCount': noteCount,
      'assetCount': assetCount,
      'encrypted': encrypted,
    });
  }

  /// 读取备份包摘要（不解压内容）。旧包没有 manifest 时回退到条目扫描。
  ///
  /// 原生通道不可用（桌面/测试）时用 archive 包解出条目名，
  /// 语义与原生一致：manifest 优先，否则按 `.md` / `assets/` 计数。
  Future<BackupSummary> inspectBackupFile(String path) async {
    final raw = await inspectBackupZip(path);
    if (raw == null) {
      return _inspectBackupWithArchive(path);
    }
    return _checkedSummary(
      raw['manifest'] as String?,
      noteCount: (raw['noteCount'] as num?)?.toInt() ?? 0,
      assetCount: (raw['assetCount'] as num?)?.toInt() ?? 0,
    );
  }

  // 确认弹层和实际恢复都以文件为准，不能拿缺少笔记或附件的包替换整库。
  BackupSummary _checkedSummary(
    String? manifest, {
    required int noteCount,
    required int assetCount,
  }) {
    final summary = BackupSummary.fromManifest(
      manifest,
      noteCount: noteCount,
      assetCount: assetCount,
    );
    if ((manifest != null && !summary.hasManifest) ||
        summary.noteCount != noteCount ||
        summary.assetCount != assetCount) {
      throw const BackupCorruptException(1, reason: '备份清单与文件不符');
    }
    return summary;
  }

  Future<BackupSummary> _inspectBackupWithArchive(String path) async {
    final Uint8List bytes = await File(path).readAsBytes();
    final Archive archive = ZipDecoder().decodeBytes(bytes);
    String? manifest;
    var notes = 0;
    var assets = 0;
    for (final ArchiveFile entry in archive.files) {
      if (!entry.isFile) {
        continue;
      }
      final String name = entry.name.replaceAll('\\', '/');
      if (_skipRestoreEntry(name)) {
        continue;
      }
      if (name == 'manifest.json') {
        manifest = utf8.decode(entry.content as List<int>, allowMalformed: true);
      } else if (name.startsWith('assets/')) {
        assets += 1;
      } else if (name.toLowerCase().endsWith('.md')) {
        notes += 1;
      }
    }
    return _checkedSummary(
      manifest,
      noteCount: notes,
      assetCount: assets,
    );
  }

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

  /// 清理导出临时目录里超过 1 小时的残留文件。
  ///
  /// 正常情况下导出结束会自己删；进程恰好在写盘瞬间被杀时才会留下
  /// 明文/zip 副本。启动时兜底清一遍，1 小时门槛避免误删正在用的文件。
  Future<void> cleanTempDir() async {
    final DateTime now = DateTime.now();
    final Directory directory = Directory(p.join(_store.root.path, 'tmp'));
    if (await directory.exists()) {
      try {
        await for (final entity in directory.list(followLinks: false)) {
          await _deleteIfOlderThan(entity, now, const Duration(hours: 1));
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

  // ---------------------------------------------------------------------------
  // 恢复
  // ---------------------------------------------------------------------------

  /// 恢复切换日志：记录“旧目录搬去了哪里、切换前有没有 notes/assets”。
  ///
  /// 目录切换不是单个原子 syscall，进程若在两次 rename 之间被杀，下次启动
  /// 必须靠这份日志把旧目录搬回来；否则空目录会被当成当前数据。
  static const String _restoreJournalName = 'restore-journal.json';
  static int _restoreSeq = 0;

  Future<Directory> _createRestoreWorkDir() async {
    final Directory tmp = Directory(p.join(_store.root.path, 'tmp'));
    await tmp.create(recursive: true);
    final Directory work = Directory(
      p.join(
        tmp.path,
        'restore-${DateTime.now().microsecondsSinceEpoch}-${_restoreSeq++}',
      ),
    );
    await work.create(recursive: true);
    return work;
  }

  bool _skipRestoreEntry(String name) =>
      name.isEmpty || p.isAbsolute(name) || name.contains('..') ||
      name.endsWith('.tmp') || _isExcludedArchivePath(name);

  Future<void> _extractBytes(Uint8List bytes, Directory extracted) async {
    for (final entry in ZipDecoder().decodeBytes(bytes).files) {
      final name = entry.name.replaceAll('\\', '/');
      if (!entry.isFile || _skipRestoreEntry(name)) {
        continue;
      }
      final target = File(p.join(extracted.path, name));
      await target.parent.create(recursive: true);
      await target.writeAsBytes(entry.content as List<int>);
    }
  }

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
    final work = await _createRestoreWorkDir();
    final extracted = Directory(p.join(work.path, 'extracted'));
    try {
      await extracted.create();
      await extract(extracted);
      return await _restoreFromDirectory(extracted, work);
    } finally {
      // 若回滚尚未完成，日志指向的 previous 仍是原始数据，留给下次启动。
      if (!await File(p.join(_store.root.path, _restoreJournalName)).exists()) {
        await _deleteDirectoryQuietly(work);
      }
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
      if (_skipRestoreEntry(name)) {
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
      _checkedSummary(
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
      final Note prepared = await _store.prepareNoteForDisk(note, replaceBody: true);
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

    await createPreRestoreSnapshot();
    await _commitRestore(work, stagingNotes, stagingAssets);
    // 用户选中的可能正是最旧的恢复前快照，不能在读取前轮换掉它。
    try {
      await _prune(BackupKind.preRestore, BackupPolicy.preRestoreKeep);
    } on FileSystemException {
      // 已切换成功，不能因无法列出旧备份而误报恢复失败。
    }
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

    await _writeRestoreJournal(root, <String, Object?>{
      'workDir': work.path,
      'phase': 'prepared',
      'hadNotes': hadNotes,
      'hadAssets': hadAssets,
    });

    var movedNotes = false;
    var movedAssets = false;
    var placedNotes = false;
    var placedAssets = false;
    try {
      if (hadNotes) {
        await _store.notesDir.rename(oldNotes.path);
        movedNotes = true;
      }
      if (hadAssets) {
        await _store.assetsDir.rename(oldAssets.path);
        movedAssets = true;
      }
      await stagingNotes.rename(_store.notesDir.path);
      placedNotes = true;
      await stagingAssets.rename(_store.assetsDir.path);
      placedAssets = true;
      await _writeRestoreJournal(root, <String, Object?>{
        'workDir': work.path,
        'phase': 'committed',
        'hadNotes': hadNotes,
        'hadAssets': hadAssets,
      });
      await _deleteRestoreJournal(root);
    } catch (error) {
      // 立即回滚；若连回滚都失败，日志仍在，下次启动会继续尝试。
      try {
        if (placedNotes && await _store.notesDir.exists()) {
          await _deleteDirectoryQuietly(_store.notesDir);
        }
        if (placedAssets && await _store.assetsDir.exists()) {
          await _deleteDirectoryQuietly(_store.assetsDir);
        }
        if (movedNotes && await oldNotes.exists()) {
          if (await _store.notesDir.exists()) {
            await _deleteDirectoryQuietly(_store.notesDir);
          }
          await oldNotes.rename(_store.notesDir.path);
        } else if (!hadNotes) {
          await _deleteDirectoryQuietly(_store.notesDir);
        }
        if (movedAssets && await oldAssets.exists()) {
          if (await _store.assetsDir.exists()) {
            await _deleteDirectoryQuietly(_store.assetsDir);
          }
          await oldAssets.rename(_store.assetsDir.path);
        } else if (!hadAssets) {
          await _deleteDirectoryQuietly(_store.assetsDir);
        }
        await _deleteRestoreJournal(root);
      } catch (_) {
        // 交给 recoverInterruptedRestore 处理。
      }
      rethrow;
    }
  }

  static Future<void> _writeRestoreJournal(
    Directory root,
    Map<String, Object?> data,
  ) async {
    final File journal = File(p.join(root.path, _restoreJournalName));
    final File tmp = File('${journal.path}.tmp');
    await tmp.writeAsString(jsonEncode(data), flush: true);
    await tmp.rename(journal.path);
  }

  static Future<void> _deleteRestoreJournal(Directory root) async {
    try {
      final File journal = File(p.join(root.path, _restoreJournalName));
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
    final File journal = File(p.join(root.path, _restoreJournalName));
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
    final String rawWork = data['workDir'] is String ? data['workDir'] as String : '';
    final String tmpRoot = p.normalize(p.join(root.path, 'tmp'));
    final String workPath = p.normalize(rawWork);
    final bool workInsideTmp =
        rawWork.isNotEmpty && p.isWithin(tmpRoot, workPath);

    try {
      if (workInsideTmp) {
        final Directory work = Directory(workPath);
        final Directory previous = Directory(p.join(work.path, 'previous'));
        if (phase != 'committed') {
          final Directory notesDir = Directory(p.join(root.path, 'notes'));
          final Directory assetsDir = Directory(p.join(root.path, 'assets'));
          final Directory oldNotes = Directory(p.join(previous.path, 'notes'));
          final Directory oldAssets = Directory(p.join(previous.path, 'assets'));
          if (hadNotes && await oldNotes.exists()) {
            await _deleteDirectoryQuietly(notesDir);
            await oldNotes.rename(notesDir.path);
          } else if (!hadNotes) {
            await _deleteDirectoryQuietly(notesDir);
          }
          if (hadAssets && await oldAssets.exists()) {
            await _deleteDirectoryQuietly(assetsDir);
            await oldAssets.rename(assetsDir.path);
          } else if (!hadAssets) {
            await _deleteDirectoryQuietly(assetsDir);
          }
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
      // 目录读不全时保守返回已读到的部分。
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

  // ---------------------------------------------------------------------------
  // 导出
  // ---------------------------------------------------------------------------

  /// 生成导出 zip 到指定路径（原生流式压缩）。
  ///
  /// [includeLocked] 为 false（默认）时排除锁定笔记的正文和附件。
  /// 为 true 时先把锁定正文解密写成临时明文文件，再在 zip 里替换掉密文
  /// 条目 —— 调用方必须先完成身份验证。单条解密失败时保持原密文条目，
  /// 不让一条坏数据拖垮整次导出。
  ///
  /// [encrypt] 只影响 manifest 里的 `encrypted` 标记：真正的加密由调用方
  /// 在打包完成后用 `encryptBackupFile` 执行（先有 zip 才能加密）。
  ///
  /// 导出给用户的包里不写真实 `settings.json`：里面有应用锁 PIN 的
  /// PBKDF2 哈希和盐，6 位数字 PIN 离开设备后可以离线枚举。这里写一份
  /// 只含主题/密度的脱敏版本。
  Future<File> buildExportZipToFile(
    String targetPath, {
    bool includeLocked = false,
    bool encrypt = false,
  }) async {
    final file = File(targetPath);
    await file.parent.create(recursive: true);
    final excludes = <String>[];
    final overrides = <String, String>{};
    final tempFiles = <File>[];
    try {
      for (final note in await _store.loadNotes()) {
        if (!note.locked) {
          continue;
        }
        final relative = p.relative(_store.pathFor(note), from: _store.root.path);
        if (!includeLocked) {
          excludes.add(relative);
          excludes.add('assets/${note.id}');
          continue;
        }
        try {
          final plain = await _store.readNoteBody(note);
          final tmp = await createTempExportFile('plain-${note.id}.md');
          await tmp.writeAsString(
            note.copyWith(body: plain, locked: false).encode(),
            flush: true,
          );
          overrides[relative] = tmp.path;
          tempFiles.add(tmp);
        } catch (_) {
          // 密钥失效/文件损坏：这条保持密文原样导出，其余照常。
        }
      }
      final settingsOverride = await _writeRedactedSettings(tempFiles);
      if (settingsOverride != null) {
        overrides['settings.json'] = settingsOverride;
      } else {
        excludes.add('settings.json');
      }
      final List<String> archiveExcludes = <String>[
        ..._alwaysExcluded,
        ...await _legacyExportDirs(),
        ...excludes,
      ];
      // 与空间检查共用一次遍历：导出前不再单独统计一遍条目数。
      final _BackupSourceStats stats =
          await _scanBackupSource(extraExcludes: archiveExcludes);
      final String manifestJson = await _manifestJson(
        kind: 'export',
        noteCount: stats.noteCount,
        assetCount: stats.assetCount,
        encrypted: encrypt,
      );
      final File manifest = await createTempExportFile('manifest.json');
      await manifest.writeAsString(manifestJson, flush: true);
      tempFiles.add(manifest);
      overrides['manifest.json'] = manifest.path;
      await zipNotesToFile(
        sourceRoot: _store.root.path,
        targetPath: file.path,
        excludes: archiveExcludes,
        overrides: overrides,
      );
      return file;
    } finally {
      for (final tmp in tempFiles) {
        try {
          if (await tmp.exists()) {
            await tmp.delete();
          }
        } catch (_) {
          // 临时明文/配置删不掉也不影响导出结果。
        }
      }
    }
  }

  /// 生成脱敏的 `settings.json` 临时文件（只保留主题、密度、截屏开关）。
  Future<String?> _writeRedactedSettings(List<File> tempFiles) async {
    try {
      final settings = await _store.loadSettings();
      final tmp = await createTempExportFile('export-settings.json');
      await tmp.writeAsString(
        jsonEncode(<String, Object?>{
          'theme': settings.theme.wireValue,
          'density': settings.density.wireValue,
          'secureScreen': settings.secureScreen,
        }),
        flush: true,
      );
      tempFiles.add(tmp);
      return tmp.path;
    } catch (_) {
      // 读不到设置就跳过覆盖，导出的包里不带 settings.json 也无妨。
      return null;
    }
  }

  /// 生成包含全部笔记与附件的 zip（在后台 isolate 执行）。
  ///
  /// 结构：.md 平铺在根目录、附件在 `assets/<noteId>/`，
  /// 解压后正文里的相对引用依然能打开。
  ///
  /// 仅用于原生通道不可用的桌面/测试环境与加密包兜底；Android 主通道走
  /// [buildExportZipToFile] 的流式实现，不会把整包读进内存。
  Future<Uint8List> buildExportZip({
    Set<String> excludeNoteIds = const <String>{},
    String? manifestJson,
  }) {
    return compute(
      _buildExportZipSync,
      (
        _store.notesDir.path,
        _store.assetsDir.path,
        excludeNoteIds,
        manifestJson,
      ),
    );
  }

  /// 必须是顶层/静态函数才能进 isolate。
  static Future<Uint8List> _buildExportZipSync(
    (String, String, Set<String>, String?) dirs,
  ) async {
    final (notesPath, assetsPath, excludeIds, manifestJson) = dirs;
    final archive = Archive();
    var noteCount = 0;
    var assetCount = 0;
    final notesDir = Directory(notesPath);
    if (await notesDir.exists()) {
      await for (final entity
          in notesDir.list(recursive: true, followLinks: false)) {
        if (entity is! File) {
          continue;
        }
        if (!entity.path.toLowerCase().endsWith('.md')) {
          continue;
        }
        if (excludeIds.contains(p.basenameWithoutExtension(entity.path))) {
          continue;
        }
        final bytes = await entity.readAsBytes();
        archive.addFile(
          ArchiveFile(p.basename(entity.path), bytes.length, bytes),
        );
        noteCount += 1;
      }
    }
    final assetsDir = Directory(assetsPath);
    if (await assetsDir.exists()) {
      await for (final entity
          in assetsDir.list(recursive: true, followLinks: false)) {
        if (entity is! File) {
          continue;
        }
        if (entity.path.endsWith('.tmp')) {
          continue;
        }
        final rel = p.relative(entity.path, from: assetsDir.path);
        // 附件按 `<noteId>/...` 存放：锁定笔记的整个附件目录一起排除。
        if (excludeIds.contains(rel.split(Platform.pathSeparator).first) ||
            excludeIds.contains(rel.split('/').first)) {
          continue;
        }
        final bytes = await entity.readAsBytes();
        archive.addFile(ArchiveFile('assets/$rel', bytes.length, bytes));
        assetCount += 1;
      }
    }
    if (manifestJson != null) {
      try {
        final decoded = jsonDecode(manifestJson);
        if (decoded is Map<String, dynamic>) {
          // 计数以真正写进包的条目为准：调用方传入的只是预估。
          decoded['noteCount'] = noteCount;
          decoded['assetCount'] = assetCount;
          final bytes = utf8.encode(jsonEncode(decoded));
          archive.addFile(
            ArchiveFile('manifest.json', bytes.length, bytes),
          );
        }
      } catch (_) {
        // manifest 拼装失败不影响数据本身，跳过即可。
      }
    }
    // archive 4 起 encode() 返回非空字节，不再需要空值兜底。
    final encoded = ZipEncoder().encode(archive);
    return Uint8List.fromList(encoded);
  }
}

/// 应用私有备份的来源类型。
enum BackupKind {
  auto('自动备份', 'auto-'),
  manual('手动备份', 'manual-'),
  preRestore('恢复前快照', 'pre-restore-');

  const BackupKind(this.label, this.prefix);

  /// 设置页/弹层展示用。
  final String label;

  /// 文件名前缀（`backups/` 里的备份按它区分来源）。
  final String prefix;

  static BackupKind ofName(String name) {
    if (name.startsWith(preRestore.prefix)) {
      return preRestore;
    }
    if (name.startsWith(manual.prefix)) {
      return manual;
    }
    return auto;
  }
}

/// 剩余空间放不下一份备份（见 `BackupService._ensureBackupSpace`）。
class BackupSpaceException implements Exception {
  const BackupSpaceException({
    required this.neededBytes,
    required this.freeBytes,
    this.action = '备份',
  });

  /// 备份包需要写入的数据量。
  final int neededBytes;

  /// 备份开始前分区的剩余空间。
  final int freeBytes;

  /// 失败时正在做的事：「备份」或「生成恢复前快照」。
  final String action;

  String get message =>
      '空间不足，未$action：需要 ${storageSizeLabel(neededBytes)}，'
      '可用 ${storageSizeLabel(freeBytes)}。清理手机存储后重试';

  @override
  String toString() => message;
}

/// 备份包里存在无法解析的笔记文件：整次恢复取消，现有数据保持原样。
class BackupCorruptException implements Exception {
  const BackupCorruptException(this.invalidCount, {this.reason});

  final int invalidCount;
  final String? reason;

  String get message => '${reason ?? '备份中有 $invalidCount 篇笔记损坏或重复'}，已取消恢复，现有数据未改动';

  @override
  String toString() => message;
}

/// 备份目录里的一份 zip。
class BackupEntry {
  const BackupEntry({
    required this.file,
    required this.time,
    required this.kind,
    this.size = 0,
  });

  final File file;
  final DateTime time;
  final BackupKind kind;

  /// 备份包体积（字节）。取不到时为 0，界面据此隐藏体积文案。
  final int size;

  String get path => file.path;

  String get name => p.basename(file.path);
}

/// 备份包摘要：恢复前给用户核对「这是哪一天的哪一版」。
///
/// 新备份有 `manifest.json`（[hasManifest] 为 true）；旧备份只能靠扫描
/// 条目计数，此时 [createdAt] 为 null，界面只显示篇数/附件数。
class BackupSummary {
  const BackupSummary({
    required this.noteCount,
    required this.assetCount,
    this.createdAt,
    this.hasManifest = false,
    this.encrypted = false,
  });

  /// 解析 manifest；缺失或格式不对时退回扫描计数（不抛异常）。
  factory BackupSummary.fromManifest(
    String? raw, {
    required int noteCount,
    required int assetCount,
  }) {
    final BackupSummary fallback =
        BackupSummary(noteCount: noteCount, assetCount: assetCount);
    if (raw == null || raw.trim().isEmpty) {
      return fallback;
    }
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return fallback;
      }
      int count(Object? value, int orElse) =>
          value is num ? value.toInt() : orElse;
      final Object? created = decoded['createdAt'];
      return BackupSummary(
        noteCount: count(decoded['noteCount'], noteCount),
        assetCount: count(decoded['assetCount'], assetCount),
        createdAt: created is String ? DateTime.tryParse(created) : null,
        hasManifest: true,
        encrypted: decoded['encrypted'] == true,
      );
    } catch (_) {
      return fallback;
    }
  }

  final int noteCount;
  final int assetCount;
  final DateTime? createdAt;
  final bool hasManifest;
  final bool encrypted;

  /// `2026-11-13 · 32 篇 · 48 个附件`
  String get label {
    final List<String> parts = <String>[];
    final DateTime? time = createdAt;
    if (time != null) {
      final DateTime local = time.toLocal();
      String two(int value) => value.toString().padLeft(2, '0');
      parts.add('${local.year}-${two(local.month)}-${two(local.day)}');
    }
    parts.add('$noteCount 篇');
    parts.add('$assetCount 个附件');
    return parts.join(' · ');
  }
}

/// 备份源的一次遍历结果：体积 / 笔记数 / 附件数 / 最新修改时间。
///
/// 体积用于空间检查，数量写进 manifest，最新修改时间用于判断自动备份
/// 是否真的有新内容。
class _BackupSourceStats {
  const _BackupSourceStats({
    required this.bytes,
    required this.noteCount,
    required this.assetCount,
    this.latestModified,
  });

  final int bytes;
  final int noteCount;
  final int assetCount;
  final DateTime? latestModified;
}

/// 备份文件与它的修改时间（列表、清理共用）。
class _BackupFile {
  const _BackupFile(this.file, this.time, [this.size = 0]);

  final File file;
  final DateTime time;
  final int size;
}
