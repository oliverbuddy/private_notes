import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../app/copyright.dart';
import '../util/app_info.dart';
import '../util/native_zip.dart';
import 'backup_models.dart';
import 'note_store.dart';

/// 打包时永远排除的目录：
///  - `backups/`：备份不该把旧备份再套一层（体积翻倍），而且锁定前的
///    旧备份里是明文，带出去等于绕过单篇锁定；
///  - `trash/`：已删除的笔记不该出现在导出/备份里（既是隐私面，也会
///    在「从备份恢复」时把删掉的笔记重新复活成正常笔记）；
///  - `tmp/`：临时文件，原生 zip 已跳过；
///  - `versions/`：历史版本是本地保险，且锁定笔记的版本可能是密文/旧明文，
///    不进备份也不进导出，避免体积翻倍与隐私面扩大；
///  - `index/`：搜索索引是派生数据，里面是正文分词后的明文，删掉会自动重建。
const List<String> backupAlwaysExcluded = <String>[
  'backups',
  'trash',
  'tmp',
  'versions',
  'index',
];

/// 归档里永不打包/恢复时跳过的路径。
///
/// `export-*` 是旧版本「导出到私有目录」留下的明文副本，里面是同一批
/// 笔记的旧快照；恢复时不该被当成独立笔记再写一遍。
bool isBackupExcludedPath(String path) {
  final String first = path.split('/').first;
  if (first.startsWith('export-')) {
    return true;
  }
  for (final dir in backupAlwaysExcluded) {
    if (path == dir || path.startsWith('$dir/')) {
      return true;
    }
  }
  return false;
}

/// 解压/恢复时要跳过的条目：越界路径、临时文件、排除目录。
bool isRestoreSkippedEntry(String name) =>
    name.isEmpty ||
    p.isAbsolute(name) ||
    name.contains('..') ||
    name.endsWith('.tmp') ||
    isBackupExcludedPath(name);

/// 归档读取与导出包生成：清单、摘要、脱敏设置、zip 流式/内存两条路径。
///
/// 从 `BackupService` 拆出来：这里只关心「一个 zip 里有什么、怎么写出来」，
/// 不涉及备份保留、空间轮换与恢复事务。
class BackupArchive {
  const BackupArchive(this._store);

  final NoteStore _store;

  /// 备份包会装进去的文件总大小（排除规则与打包一致）。
  ///
  /// 设置页用它展示「预计备份包大小」：附件多的用户能提前知道为什么慢、
  /// 为什么提示空间不足。
  Future<int> sourceBytes() async => (await scanSource()).bytes;

  /// 一次遍历得到备份源统计。
  ///
  /// 体积用于空间检查，数量写进 manifest，最新修改时间用于判断自动备份
  /// 是否需要生成。文件 mtime 反映内容修改，目录 mtime 反映增删文件；
  /// 两者都要看，否则「删掉一篇笔记」会被当成没变化。
  ///
  /// [extraExcludes] 给导出用（还要排除锁定笔记的正文与附件目录），
  /// 避免导出时再单独扫一遍树。
  Future<BackupSourceStats> scanSource({
    List<String> extraExcludes = const <String>[],
  }) async {
    var bytes = 0;
    var noteCount = 0;
    var assetCount = 0;
    DateTime? latestModified;
    final Directory root = _store.root;
    if (!await root.exists()) {
      return const BackupSourceStats(bytes: 0, noteCount: 0, assetCount: 0);
    }
    bool excluded(String relative) =>
        relative == 'settings.json' ||
        isBackupExcludedPath(relative) ||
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
    return BackupSourceStats(
      bytes: bytes,
      noteCount: noteCount,
      assetCount: assetCount,
      latestModified: latestModified,
    );
  }

  /// 导出的临时文件（写进 `<root>/tmp`，调用方用完后删除）。
  Future<File> createTempFile(String name) async {
    final directory = Directory(p.join(_store.root.path, 'tmp'));
    await directory.create(recursive: true);
    return File(p.join(directory.path, name));
  }

  /// 旧版本 `exportAll()` 留在根目录的 `export-*` 明文副本。
  ///
  /// 该方法已删除，但历史设备上可能还有残留目录；备份/导出时一并排除，
  /// 否则旧明文会被重复打包带走。
  Future<List<String>> legacyExportDirs() async {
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

  /// 写入备份包的 `manifest.json`。
  static Future<String> manifestJson({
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
  Future<BackupSummary> inspect(String path) async {
    final raw = await inspectBackupZip(path);
    if (raw == null) {
      return _inspectWithArchive(path);
    }
    return BackupSummary.verified(
      raw['manifest'] as String?,
      noteCount: (raw['noteCount'] as num?)?.toInt() ?? 0,
      assetCount: (raw['assetCount'] as num?)?.toInt() ?? 0,
    );
  }

  Future<BackupSummary> _inspectWithArchive(String path) async {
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
      if (isRestoreSkippedEntry(name)) {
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
    return BackupSummary.verified(
      manifest,
      noteCount: notes,
      assetCount: assets,
    );
  }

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
          final tmp = await createTempFile('plain-${note.id}.md');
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
        ...backupAlwaysExcluded,
        ...await legacyExportDirs(),
        ...excludes,
      ];
      // 与空间检查共用一次遍历：导出前不再单独统计一遍条目数。
      final BackupSourceStats stats =
          await scanSource(extraExcludes: archiveExcludes);
      final String manifest = await manifestJson(
        kind: 'export',
        noteCount: stats.noteCount,
        assetCount: stats.assetCount,
        encrypted: encrypt,
      );
      final File manifestFile = await createTempFile('manifest.json');
      await manifestFile.writeAsString(manifest, flush: true);
      tempFiles.add(manifestFile);
      overrides['manifest.json'] = manifestFile.path;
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
      final tmp = await createTempFile('export-settings.json');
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
