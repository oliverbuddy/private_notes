import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../util/attachment_limits.dart';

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

  String get message =>
      '${reason ?? '备份中有 $invalidCount 篇笔记损坏或重复'}，已取消恢复，现有数据未改动';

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

  /// 解析 manifest 并核对扫描出的条目数：确认弹层与实际恢复共用这份校验，
  /// 清单缺附件/数量对不上就整次取消，不拿不完整的包替换整库。
  factory BackupSummary.verified(
    String? manifest, {
    required int noteCount,
    required int assetCount,
  }) {
    final BackupSummary summary = BackupSummary.fromManifest(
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
class BackupSourceStats {
  const BackupSourceStats({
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
