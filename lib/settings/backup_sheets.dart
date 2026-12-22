import 'package:flutter/material.dart';

import '../data/backup_service.dart';
import '../theme/app_theme.dart';
import '../ui/app_field.dart';
import '../ui/pressable.dart';
import '../ui/show_sheet.dart';
import '../util/attachment_limits.dart';
import '../util/date_format.dart';

/// 「备份与恢复」弹层里可以触发的动作。
///
/// 弹层只负责呈现和选择，真正的备份/恢复逻辑仍留在 [SettingsPage]，
/// 避免 UI 与数据操作耦合（后续上平板/桌面端时，弹层可以换成对话框，
/// 动作定义不用动）。
enum BackupAction {
  /// 开启「自动备份到文件夹」（需要选择目录）。
  enableAuto,

  /// 关闭「自动备份到文件夹」。
  disableAuto,

  /// 更换已选的备份文件夹。
  changeFolder,

  /// 开启 / 关闭「外置备份口令加密」。
  toggleEncrypt,

  /// 立即备份到应用内。
  backupNow,

  /// 导出 zip（换机 / 归档）。
  exportZip,

  /// 从备份恢复。
  restore,

  /// 导入外部 Markdown 文件（一次性、低频，和恢复同属「把外部数据拿进来」）。
  importMarkdown,
}

/// 恢复来源里「从文件选择」的哨兵值。
const String pickBackupFileSentinel = '__pick_backup_file__';

/// 把 SAF 树 URI 解析成用户看得懂的文件夹名。
///
/// `content://…/tree/primary%3ADownload%2FXiaoji` → `Download/Xiaoji`。
/// 解析失败时给一个中性文案，绝不把长 URI 直接摊到界面上。
String backupFolderLabel(String? treeUri) {
  if (treeUri == null || treeUri.isEmpty) {
    return '未选择';
  }
  try {
    final String decoded = Uri.decodeComponent(treeUri);
    final String tail = decoded.split(':').last;
    // 桌面端存的是普通文件系统路径（含盘符或 / 开头），
    // 路径可能很长，只显示末两级，避免把设置页的行撑开。
    final bool looksLikePath = treeUri.startsWith('/') ||
        treeUri.contains('\\') ||
        RegExp(r'^[A-Za-z]:[\\/]').hasMatch(treeUri);
    if (looksLikePath) {
      final List<String> segments = tail
          .split(RegExp(r'[\\/]'))
          .where((String item) => item.isNotEmpty)
          .toList();
      if (segments.isEmpty) {
        return '已选择';
      }
      if (segments.length <= 2) {
        return segments.join('/');
      }
      return '…/${segments.sublist(segments.length - 2).join('/')}';
    }
    // `primary:Download/Xiaoji` 里的卷名在冒号前，冒号后就是用户选的路径，
    // 所以这里原样拼回去即可（例如 `Download/Xiaoji`）。
    final List<String> parts =
        tail.split('/').where((String item) => item.isNotEmpty).toList();
    if (parts.isEmpty) {
      return '已选择';
    }
    return parts.join('/');
  } catch (_) {
    return '已选择';
  }
}

/// 「备份与恢复」总入口。
///
/// 设计对齐主流笔记 App（滴答清单的「备份与还原」、Bear/Joplin 的
/// 自动备份设置）：只保留一个入口，内部把「自动备份」做成开关，
/// 手动动作按用户意图命名（立即备份 / 导出 zip / 从备份恢复），
/// 不再把「备份」和「自动备份到文件夹」并排成两个看起来差不多的按钮。
Future<BackupAction?> showBackupMenu(
  BuildContext context, {
  required bool autoEnabled,
  required bool autoBusy,
  required bool encrypted,
  required String autoStatusLabel,
  required String folderLabel,
  required String lastBackupLabel,
  Future<int>? backupBytes,
  int lockedCount = 0,
}) {
  return showXiaojiSheet<BackupAction>(
    context: context,
    builder: (BuildContext sheetContext) {
      final AppColors colors = AppColors.of(sheetContext);

      String autoSubtitle() {
        // 只说「现在是什么状态、数据在哪」，不讲实现原理。
        if (!autoEnabled) {
          return '每天自动备份到应用内（保留 2 份）';
        }
        return autoStatusLabel.isEmpty
            ? '当前文件夹：$folderLabel'
            : '当前文件夹：$folderLabel · $autoStatusLabel';
      }

      return SafeArea(
        top: false,
        // 锁定提示 + 全部动作在矮屏上会超过一屏：允许滚动，底部按钮
        // 不被裁掉（内容未超高时 SingleChildScrollView 仍按内容高度收缩）。
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 20, 2),
                child: Text(
                  '备份与恢复',
                  style: AppText.sheetTitle.copyWith(color: colors.text),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 20, 8),
              child: Text(
                lastBackupLabel,
                style: TextStyle(
                  fontSize: AppFontSize.meta,
                  height: 1.5,
                  color: colors.tertiary,
                ),
              ),
            ),
            _SwitchRow(
              title: '自动备份到文件夹',
              subtitle: autoSubtitle(),
              value: autoEnabled,
              enabled: !autoBusy,
              onChanged: () => Navigator.of(sheetContext).pop(
                autoEnabled
                    ? BackupAction.disableAuto
                    : BackupAction.enableAuto,
              ),
            ),
            if (autoEnabled)
              _ActionRow(
                icon: Icons.folder_outlined,
                label: '更换文件夹',
                subtitle: folderLabel,
                onTap: () =>
                    Navigator.of(sheetContext).pop(BackupAction.changeFolder),
              ),
            if (autoEnabled)
              _SwitchRow(
                title: '加密备份包',
                subtitle: encrypted
                    ? '打开备份需要口令'
                    : '明文 zip，网盘同步时会原样上传',
                value: encrypted,
                enabled: !autoBusy,
                onChanged: () =>
                    Navigator.of(sheetContext).pop(BackupAction.toggleEncrypt),
              ),
            if (lockedCount > 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 20, 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      Icons.lock_outline_rounded,
                      size: AppIcon.chip,
                      color: colors.secondary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '有 $lockedCount 篇锁定笔记：外置自动备份与默认导出不含它们；'
                        '应用内备份只含密文，卸载后无法解密。',
                        style: TextStyle(
                          fontSize: AppFontSize.meta,
                          height: 1.5,
                          color: colors.tertiary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            _Hairline(colors: colors),
            // 附件会完整进备份（恢复是附件目录整体替换，不能排除）：给出
            // 预计包体积，用户才知道备份为什么大、为什么提示空间不足。
            FutureBuilder<int>(
              future: backupBytes,
              builder: (BuildContext context, AsyncSnapshot<int> snapshot) {
                const String base = '存到应用内';
                return _ActionRow(
                  icon: Icons.save_outlined,
                  label: '立即备份',
                  subtitle: snapshot.hasData
                      ? '$base · 预计 ${storageSizeLabel(snapshot.data!)}'
                      : base,
                  onTap: () =>
                      Navigator.of(sheetContext).pop(BackupAction.backupNow),
                );
              },
            ),
            _ActionRow(
              icon: Icons.file_upload_outlined,
              label: '导出 zip 文件…',
              subtitle: '换机或归档，可含锁定笔记明文',
              onTap: () =>
                  Navigator.of(sheetContext).pop(BackupAction.exportZip),
            ),
            _ActionRow(
              icon: Icons.restore_rounded,
              label: '从备份恢复',
              subtitle: '选一份备份或 zip，整体恢复到备份时',
              onTap: () => Navigator.of(sheetContext).pop(BackupAction.restore),
            ),
            _ActionRow(
              icon: Icons.file_download_outlined,
              label: '导入 Markdown 文件…',
              subtitle: '从其它 App 导入 .md（不含图片）',
              onTap: () =>
                  Navigator.of(sheetContext).pop(BackupAction.importMarkdown),
            ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
    },
  );
}

/// 「从备份恢复」的来源选择。
///
/// 返回备份文件路径；[pickBackupFileSentinel] 表示走系统文件选择；
/// null 表示用户取消。
Future<String?> showRestoreSourceMenu(
  BuildContext context, {
  required List<BackupEntry> backups,
}) {
  return showXiaojiSheet<String>(
    context: context,
    builder: (BuildContext sheetContext) {
      final AppColors colors = AppColors.of(sheetContext);
      return SafeArea(
        top: false,
        // 应用内备份最多 8 份（auto 2 + manual 3 + pre-restore 3），
        // 矮屏上必须可滚动，否则「从 zip 文件选择」会被挤出屏幕。
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 20, 2),
                child: Text(
                  '从备份恢复',
                  style: AppText.sheetTitle.copyWith(color: colors.text),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 20, 12),
              child: Text(
                '整库替换为备份里的笔记与附件；当前数据会先自动留一份快照。'
                // 应用内备份会占手机存储：直接给出总占用，用户才知道
                // 为什么「存储空间」里少了一截，也才知道有旧备份可清。
                '${backups.isEmpty ? '' : '\n应用内 ${backups.length} 份 · 共 '
                    '${storageSizeLabel(backups.fold<int>(0, (int sum, BackupEntry e) => sum + e.size))}'}',
                style: TextStyle(
                  fontSize: AppFontSize.meta,
                  height: 1.6,
                  color: colors.tertiary,
                ),
              ),
            ),
            if (backups.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 20, 12),
                child: Text(
                  '暂无应用内备份，可从文件选择一份 zip。',
                  style: TextStyle(
                    fontSize: AppFontSize.label,
                    height: 1.5,
                    color: colors.secondary,
                  ),
                ),
              )
            else
              for (final BackupEntry entry in backups)
                _BackupEntryRow(
                  entry: entry,
                  onTap: () => Navigator.of(sheetContext).pop(entry.path),
                ),
            _Hairline(colors: colors),
            _ActionRow(
              icon: Icons.folder_open_rounded,
              label: '从 zip 文件选择…',
              onTap: () =>
                  Navigator.of(sheetContext).pop(pickBackupFileSentinel),
            ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
    },
  );
}

/// 开关行：整行可点，右侧是标准开关。
class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.enabled,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool value;
  final bool enabled;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final AppColors colors = AppColors.of(context);
    return AppPressable(
      onTap: enabled ? onChanged : null,
      pressedScale: 1,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: AppFontSize.body,
                      color: enabled ? colors.text : colors.tertiary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: AppFontSize.caption,
                      height: 1.5,
                      color: colors.tertiary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Switch(
              value: value,
              onChanged: enabled ? (_) => onChanged() : null,
            ),
          ],
        ),
      ),
    );
  }
}

/// 动作行：标题 + 可选副标题 + 右侧箭头。
class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.label,
    required this.onTap,
    this.subtitle,
    this.icon,
  });

  final String label;
  final String? subtitle;
  final IconData? icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final AppColors colors = AppColors.of(context);
    return AppPressable(
      onTap: onTap,
      pressedScale: 1,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 11, 16, 11),
        child: Row(
          children: <Widget>[
            if (icon != null) ...<Widget>[
              Icon(icon, size: AppIcon.action, color: colors.secondary),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    label,
                    style: TextStyle(
                        fontSize: AppFontSize.summary, color: colors.text),
                  ),
                  if (subtitle != null) ...<Widget>[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        fontSize: AppFontSize.caption,
                        height: 1.5,
                        color: colors.tertiary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded,
                size: AppIcon.chevron, color: colors.tertiary),
          ],
        ),
      ),
    );
  }
}

/// 备份列表里的一条：时间为主、类型为辅。
class _BackupEntryRow extends StatelessWidget {
  const _BackupEntryRow({required this.entry, required this.onTap});

  final BackupEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final AppColors colors = AppColors.of(context);
    return AppPressable(
      onTap: onTap,
      pressedScale: 1,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Row(
          children: <Widget>[
            Icon(_backupIcon(entry.kind),
                size: AppIcon.action, color: colors.secondary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    formatListTime(entry.time),
                    style: TextStyle(
                        fontSize: AppFontSize.summary, color: colors.text),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    entry.size > 0
                        ? '${entry.kind.label} · ${storageSizeLabel(entry.size)}'
                        : entry.kind.label,
                    style: TextStyle(
                        fontSize: AppFontSize.caption, color: colors.tertiary),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded,
                size: AppIcon.chevron, color: colors.tertiary),
          ],
        ),
      ),
    );
  }

  IconData _backupIcon(BackupKind kind) {
    switch (kind) {
      case BackupKind.auto:
        return Icons.schedule_outlined;
      case BackupKind.manual:
        return Icons.save_alt_outlined;
      case BackupKind.preRestore:
        return Icons.history_outlined;
    }
  }
}

class _Hairline extends StatelessWidget {
  const _Hairline({required this.colors});

  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 0.5,
      margin: const EdgeInsets.only(left: 20),
      color: colors.dividerStrong,
    );
  }
}

/// 备份口令输入弹层。
///
/// [creating] 为 true 时输入两次（设置新口令），false 时输入一次（恢复）。
/// 口令只在内存里交给原生加密，不写入任何文件；外置备份需要的副本
/// 由 Keystore 封存（见 NoteSettings.backupPasswordSealed）。
/// 返回 null 表示用户取消。
Future<String?> showBackupPasswordSheet(
  BuildContext context, {
  required bool creating,
}) {
  return showXiaojiSheet<String>(
    context: context,
    builder: (BuildContext sheetContext) =>
        _BackupPasswordSheet(creating: creating),
  );
}

class _BackupPasswordSheet extends StatefulWidget {
  const _BackupPasswordSheet({required this.creating});

  final bool creating;

  @override
  State<_BackupPasswordSheet> createState() => _BackupPasswordSheetState();
}

class _BackupPasswordSheetState extends State<_BackupPasswordSheet> {
  final TextEditingController _password = TextEditingController();
  final TextEditingController _confirm = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  void _submit() {
    final String password = _password.text.trim();
    if (password.length < 6) {
      setState(() => _error = '口令至少 6 位');
      return;
    }
    if (widget.creating && password != _confirm.text.trim()) {
      setState(() => _error = '两次输入不一致');
      return;
    }
    Navigator.of(context).pop(password);
  }

  @override
  Widget build(BuildContext context) {
    final AppColors colors = AppColors.of(context);
    final double keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 16 + keyboard),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              widget.creating ? '设置备份口令' : '输入备份口令',
              style: AppText.sheetTitle.copyWith(color: colors.text),
            ),
            const SizedBox(height: 6),
            Text(
              widget.creating
                  ? '备份包会用这个口令加密（AES-256）。口令不会存明文，'
                      '忘记后这份备份将无法恢复。'
                  : '这份备份是口令加密的，输入当时设置的口令。',
              style: TextStyle(
                fontSize: AppFontSize.meta,
                height: 1.6,
                color: colors.tertiary,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              autofocus: true,
              obscureText: true,
              textInputAction:
                  widget.creating ? TextInputAction.next : TextInputAction.done,
              onSubmitted: widget.creating ? null : (_) => _submit(),
              style: TextStyle(fontSize: AppFontSize.body, color: colors.text),
              decoration: appFieldDecoration(context, hintText: '备份口令'),
            ),
            if (widget.creating) ...<Widget>[
              const SizedBox(height: 10),
              TextField(
                controller: _confirm,
                obscureText: true,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                style:
                    TextStyle(fontSize: AppFontSize.body, color: colors.text),
                decoration: appFieldDecoration(context, hintText: '再次输入口令'),
              ),
            ],
            if (_error != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(
                  fontSize: AppFontSize.caption,
                  color: colors.danger,
                ),
              ),
            ],
            const SizedBox(height: 16),
            Row(
              children: <Widget>[
                Expanded(
                  child: AppSheetButton(
                    label: '取消',
                    background: colors.surface2,
                    foreground: colors.secondary,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: AppSheetButton(
                    label: widget.creating ? '确定' : '解密',
                    background: colors.surface2,
                    foreground: colors.accent,
                    onTap: _submit,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
