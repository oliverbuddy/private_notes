import 'package:flutter/material.dart';

/// 主题偏好。落盘时用 [wireValue]，不用枚举下标 —— 下标一改就全乱。
enum AppThemeMode {
  system('system', '跟随系统'),
  light('light', '浅色'),
  dark('dark', '深色');

  const AppThemeMode(this.wireValue, this.label);

  final String wireValue;
  final String label;

  ThemeMode get themeMode {
    switch (this) {
      case AppThemeMode.system:
        return ThemeMode.system;
      case AppThemeMode.light:
        return ThemeMode.light;
      case AppThemeMode.dark:
        return ThemeMode.dark;
    }
  }

  static AppThemeMode fromWire(String? raw) {
    for (final mode in AppThemeMode.values) {
      if (mode.wireValue == raw) {
        return mode;
      }
    }
    return AppThemeMode.system;
  }
}

/// 列表密度。
enum ListDensity {
  comfortable('comfortable', '舒适'),
  compact('compact', '紧凑');

  const ListDensity(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static ListDensity fromWire(String? raw) {
    for (final density in ListDensity.values) {
      if (density.wireValue == raw) {
        return density;
      }
    }
    return ListDensity.comfortable;
  }
}

/// 列表排序方式。置顶始终排在最前，排序只影响同一组内部。
///
/// 只保留主流笔记应用都有的两种：更新时间、创建时间。
/// 「按标题」在这个以首行为标题的应用里收益很低，竞品也不提供。
enum SortOrder {
  updated('updated', '按更新时间'),
  created('created', '按创建时间');

  const SortOrder(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static SortOrder fromWire(String? raw) {
    for (final order in SortOrder.values) {
      if (order.wireValue == raw) {
        return order;
      }
    }
    return SortOrder.updated;
  }
}

/// `settings.json` 的内存模型。
///
/// 用不可变对象 + `copyWith`：根 widget 靠对象身份判断「设置真的变了吗」，
/// 没变就不重建 ThemeData，避免打字时整棵树重排。
@immutable
class NoteSettings {
  const NoteSettings({
    this.theme = AppThemeMode.system,
    this.density = ListDensity.comfortable,
    this.sortOrder = SortOrder.updated,
    this.lockEnabled = false,
    this.autoLockSeconds = 0,
    this.pinHash,
    this.pinSalt,
    this.pinFailedAttempts = 0,
    this.pinLockedUntil,
    this.pinLockedUntilElapsed,
    this.secureScreen = true,
    this.externalBackupUri,
    this.lastExternalBackupAt,
    this.backupEncrypted = false,
    this.backupPasswordSealed,
    this.backupTipShown = false,
  });

  final AppThemeMode theme;
  final ListDensity density;

  /// 列表排序：置顶优先，其余按这里指定的字段。
  final SortOrder sortOrder;

  /// 应用锁开关。
  final bool lockEnabled;

  /// 退到后台多久后自动锁定（0 = 立即，60 / 300 秒）。
  final int autoLockSeconds;

  /// 设备没有安全锁屏时的备用 PIN（PBKDF2 哈希 + 盐，均 base64）。
  final String? pinHash;
  final String? pinSalt;

  /// 连续输错 PIN 的次数（解锁成功后清零）。
  ///
  /// 6 位 PIN 只有一百万个组合，不节流的话对着锁屏页慢慢试也能试开；
  /// 这个计数和下面的锁定截止时间是跨重启生效的。
  final int pinFailedAttempts;

  /// PIN 处于退避窗口时的截止时间（ISO 字符串）；null = 不在退避中。
  final String? pinLockedUntil;

  /// 退避截止时间对应的开机单调毫秒数（`elapsedRealtime`）。
  ///
  /// 墙钟可以被用户往前拨来提前结束退避；校验时取墙钟与单调时钟的
  /// 较大值，拨快时间也绕不过等待。旧数据 / 非 Android 环境为 null。
  final int? pinLockedUntilElapsed;

  /// 锁定期间、以及离开前台期间禁止截屏 / 多任务预览（FLAG_SECURE）。
  final bool secureScreen;

  /// 外置备份目录（SAF 树 URI）；null = 未开启。
  ///
  /// 存在用户选的位置（SD 卡 / 其他 App 的文件夹）而不是应用私有目录，
  /// 解决「手机丢了，数据和备份一起没」的问题。
  final String? externalBackupUri;

  /// 上一次外置备份的时间（ISO 字符串，24 小时节奏用）。
  final String? lastExternalBackupAt;

  /// 外置备份是否用口令加密（导出时单独询问，不受这里影响）。
  final bool backupEncrypted;

  /// 备份口令的 Keystore 密文（`sealText` 结果）。
  ///
  /// 绝不存明文：settings.json 会随导出包离开设备，6 位口令存明文
  /// 等于没有加密。换机后 Keystore 密钥不同，这里解不开，需要重新设置。
  final String? backupPasswordSealed;

  /// 主页的「数据只存在本机」提示是否已经展示/关闭过（只提醒一次）。
  final bool backupTipShown;

  ThemeMode get themeMode => theme.themeMode;

  NoteSettings copyWith({
    AppThemeMode? theme,
    ListDensity? density,
    SortOrder? sortOrder,
    bool? lockEnabled,
    int? autoLockSeconds,
    String? pinHash,
    String? pinSalt,
    int? pinFailedAttempts,
    String? pinLockedUntil,
    int? pinLockedUntilElapsed,
    bool clearPinLockout = false,
    bool? secureScreen,
    String? externalBackupUri,
    String? lastExternalBackupAt,
    bool? backupEncrypted,
    String? backupPasswordSealed,
    bool? backupTipShown,
    bool clearExternalBackup = false,
    bool clearBackupPassword = false,
  }) {
    return NoteSettings(
      theme: theme ?? this.theme,
      density: density ?? this.density,
      sortOrder: sortOrder ?? this.sortOrder,
      lockEnabled: lockEnabled ?? this.lockEnabled,
      autoLockSeconds: autoLockSeconds ?? this.autoLockSeconds,
      pinHash: pinHash ?? this.pinHash,
      pinSalt: pinSalt ?? this.pinSalt,
      pinFailedAttempts: pinFailedAttempts ?? this.pinFailedAttempts,
      // 退避结束要真正清空（可空字段没法用 ?? 表达「清空」）。
      pinLockedUntil: clearPinLockout
          ? null
          : (pinLockedUntil ?? this.pinLockedUntil),
      pinLockedUntilElapsed: clearPinLockout
          ? null
          : (pinLockedUntilElapsed ?? this.pinLockedUntilElapsed),
      secureScreen: secureScreen ?? this.secureScreen,
      // 可空字段没法用 ?? 表达「清空」，关闭外置备份时显式传 clear。
      externalBackupUri: clearExternalBackup
          ? null
          : (externalBackupUri ?? this.externalBackupUri),
      lastExternalBackupAt:
          lastExternalBackupAt ?? this.lastExternalBackupAt,
      backupEncrypted: backupEncrypted ?? this.backupEncrypted,
      backupPasswordSealed: clearBackupPassword
          ? null
          : (backupPasswordSealed ?? this.backupPasswordSealed),
      backupTipShown: backupTipShown ?? this.backupTipShown,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'theme': theme.wireValue,
        'density': density.wireValue,
        'sortOrder': sortOrder.wireValue,
        'lockEnabled': lockEnabled,
        'autoLockSeconds': autoLockSeconds,
        if (pinHash != null) 'pinHash': pinHash,
        if (pinSalt != null) 'pinSalt': pinSalt,
        if (pinFailedAttempts > 0) 'pinFailedAttempts': pinFailedAttempts,
        if (pinLockedUntil != null) 'pinLockedUntil': pinLockedUntil,
        if (pinLockedUntilElapsed != null)
          'pinLockedUntilElapsed': pinLockedUntilElapsed,
        'secureScreen': secureScreen,
        if (externalBackupUri != null) 'externalBackupUri': externalBackupUri,
        if (lastExternalBackupAt != null)
          'lastExternalBackupAt': lastExternalBackupAt,
        'backupEncrypted': backupEncrypted,
        if (backupPasswordSealed != null)
          'backupPasswordSealed': backupPasswordSealed,
        'backupTipShown': backupTipShown,
      };

  /// 容错解析：字段缺失或类型不对都回落到默认值，配置文件坏掉不能让 app 起不来。
  ///
  /// 不能写成 `json['theme'] as String?`：字段被手改成数字时那是一次运行时
  /// `TypeError`，会把整条 `settings.json` 连带 app 一起打挂。先 `is` 判类型，
  /// 才配得上「类型不对也回落默认值」这句承诺。
  static NoteSettings fromJson(Map<String, dynamic> json) {
    final theme = json['theme'];
    final density = json['density'];
    final sortOrder = json['sortOrder'];
    final lockEnabled = json['lockEnabled'];
    final autoLockSeconds = json['autoLockSeconds'];
    final pinHash = json['pinHash'];
    final pinSalt = json['pinSalt'];
    final pinFailedAttempts = json['pinFailedAttempts'];
    final pinLockedUntil = json['pinLockedUntil'];
    final pinLockedUntilElapsed = json['pinLockedUntilElapsed'];
    final secureScreen = json['secureScreen'];
    final externalBackupUri = json['externalBackupUri'];
    final lastExternalBackupAt = json['lastExternalBackupAt'];
    final backupEncrypted = json['backupEncrypted'];
    final backupPasswordSealed = json['backupPasswordSealed'];
    final backupTipShown = json['backupTipShown'];
    return NoteSettings(
      theme: AppThemeMode.fromWire(theme is String ? theme : null),
      density: ListDensity.fromWire(density is String ? density : null),
      sortOrder: SortOrder.fromWire(sortOrder is String ? sortOrder : null),
      lockEnabled: lockEnabled is bool ? lockEnabled : false,
      autoLockSeconds: autoLockSeconds is int ? autoLockSeconds : 0,
      pinHash: pinHash is String && pinHash.isNotEmpty ? pinHash : null,
      pinSalt: pinSalt is String && pinSalt.isNotEmpty ? pinSalt : null,
      pinFailedAttempts:
          pinFailedAttempts is int && pinFailedAttempts > 0
              ? pinFailedAttempts
              : 0,
      pinLockedUntil:
          pinLockedUntil is String && pinLockedUntil.isNotEmpty
              ? pinLockedUntil
              : null,
      pinLockedUntilElapsed: pinLockedUntilElapsed is int &&
              pinLockedUntilElapsed > 0
          ? pinLockedUntilElapsed
          : null,
      secureScreen: secureScreen is bool ? secureScreen : true,
      externalBackupUri: externalBackupUri is String && externalBackupUri.isNotEmpty
          ? externalBackupUri
          : null,
      lastExternalBackupAt:
          lastExternalBackupAt is String && lastExternalBackupAt.isNotEmpty
              ? lastExternalBackupAt
              : null,
      backupEncrypted: backupEncrypted is bool ? backupEncrypted : false,
      backupPasswordSealed:
          backupPasswordSealed is String && backupPasswordSealed.isNotEmpty
              ? backupPasswordSealed
              : null,
      backupTipShown: backupTipShown is bool ? backupTipShown : false,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is NoteSettings &&
      other.theme == theme &&
      other.density == density &&
      other.sortOrder == sortOrder &&
      other.lockEnabled == lockEnabled &&
      other.autoLockSeconds == autoLockSeconds &&
      other.pinHash == pinHash &&
      other.pinSalt == pinSalt &&
      other.pinFailedAttempts == pinFailedAttempts &&
      other.pinLockedUntil == pinLockedUntil &&
      other.pinLockedUntilElapsed == pinLockedUntilElapsed &&
      other.secureScreen == secureScreen &&
      other.externalBackupUri == externalBackupUri &&
      other.lastExternalBackupAt == lastExternalBackupAt &&
      other.backupEncrypted == backupEncrypted &&
      other.backupPasswordSealed == backupPasswordSealed &&
      other.backupTipShown == backupTipShown;

  @override
  int get hashCode => Object.hash(
        theme,
        density,
        sortOrder,
        lockEnabled,
        autoLockSeconds,
        pinHash,
        pinSalt,
        pinFailedAttempts,
        pinLockedUntil,
        pinLockedUntilElapsed,
        secureScreen,
        externalBackupUri,
        lastExternalBackupAt,
        backupEncrypted,
        backupPasswordSealed,
        backupTipShown,
      );
}
