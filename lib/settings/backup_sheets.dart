import 'package:flutter/material.dart';

import '../data/backup_service.dart';
import '../theme/app_theme.dart';
import '../ui/app_field.dart';
import '../ui/pressable.dart';
import '../ui/show_sheet.dart';
import '../util/attachment_limits.dart';
import '../util/date_format.dart';

/// 一次导出选择：是否包含锁定笔记明文、是否口令加密。
class BackupExportOptions {
  const BackupExportOptions({
    required this.includeLocked,
    required this.encrypt,
  });

  final bool includeLocked;
  final bool encrypt;
}

/// 恢复来源里「从文件选择」的哨兵值。
const String pickBackupFileSentinel = '__pick_backup_file__';

/// 导出选项合并成一个弹层，避免连续询问锁定笔记与加密方式。
Future<BackupExportOptions?> showBackupExportOptionsSheet(
  BuildContext context, {
  required int lockedCount,
}) {
  bool includeLocked = false;
  bool encrypt = false;
  return showXiaojiSheet<BackupExportOptions>(
    context: context,
    builder: (BuildContext sheetContext) => StatefulBuilder(
      builder: (BuildContext context, StateSetter setState) {
        final AppColors colors = AppColors.of(context);
        return _ExportOptionsBody(
          colors: colors,
          lockedCount: lockedCount,
          includeLocked: includeLocked,
          encrypt: encrypt,
          onIncludeLocked: (bool value) =>
              setState(() => includeLocked = value),
          onEncrypt: (bool value) => setState(() => encrypt = value),
          onContinue: () => Navigator.of(sheetContext).pop(
            BackupExportOptions(includeLocked: includeLocked, encrypt: encrypt),
          ),
        );
      },
    ),
  );
}

class _ExportOptionsBody extends StatelessWidget {
  const _ExportOptionsBody({
    required this.colors,
    required this.lockedCount,
    required this.includeLocked,
    required this.encrypt,
    required this.onIncludeLocked,
    required this.onEncrypt,
    required this.onContinue,
  });

  final AppColors colors;
  final int lockedCount;
  final bool includeLocked;
  final bool encrypt;
  final ValueChanged<bool> onIncludeLocked;
  final ValueChanged<bool> onEncrypt;
  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          AppSpace.page,
          6,
          AppSpace.page,
          AppSpace.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text('导出到文件',
                style: AppText.sheetTitle.copyWith(color: colors.text)),
            const SizedBox(height: 12),
            if (lockedCount > 0) ...<Widget>[
              Text('锁定笔记 · $lockedCount 篇',
                  style: AppText.caption.copyWith(color: colors.secondary)),
              const SizedBox(height: 6),
              _option(
                  context, '不含锁定笔记（默认）', false, includeLocked, onIncludeLocked),
              _option(
                  context, '含锁定笔记（明文）', true, includeLocked, onIncludeLocked),
              const SizedBox(height: 12),
            ],
            Text('备份文件格式',
                style: AppText.caption.copyWith(color: colors.secondary)),
            const SizedBox(height: 6),
            _option(context, '明文 zip', false, encrypt, onEncrypt),
            _option(context, '口令加密', true, encrypt, onEncrypt),
            const SizedBox(height: 16),
            AppSheetButton(
              label: '继续',
              background: colors.fabBackground,
              foreground: colors.fabForeground,
              onTap: onContinue,
            ),
          ],
        ),
      ),
    );
  }

  Widget _option(BuildContext context, String label, bool value,
      bool groupValue, ValueChanged<bool> onChanged) {
    final bool checked = groupValue == value;
    // 整行卡片 + 0.5 描边：选中项用主色浅底和主色描边，
    // 和设置页分组卡片是同一套「浮起来一层」的语言，不再是裸 Radio 行。
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.sm),
      child: AppPressable(
        onTap: () => onChanged(value),
        pressedColor: AppPress.overlay(context),
        pressedScale: 0.99,
        pressedOpacity: 1,
        child: Container(
          height: AppSize.actionRow,
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
          decoration: ShapeDecoration(
            color: checked ? colors.accentBg : colors.page,
            shape: AppShape.outlined(
              AppRadius.block,
              checked ? colors.chipBorderSelected : colors.chipBorder,
            ),
          ),
          child: Row(
            children: <Widget>[
              Icon(
                checked
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                size: AppIcon.action,
                color: checked ? colors.accent : colors.tertiary,
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Text(label,
                    style: AppText.body.copyWith(color: colors.text)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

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
                padding: const EdgeInsets.fromLTRB(
                  AppSpace.page,
                  6,
                  AppSpace.page,
                  2,
                ),
                child: Text(
                  '从备份恢复',
                  style: AppText.sheetTitle.copyWith(color: colors.text),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpace.page,
                  4,
                  AppSpace.page,
                  12,
                ),
                child: Text(
                  '整库替换为备份里的笔记与附件，恢复前会保留当前快照。'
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
                  padding: const EdgeInsets.fromLTRB(
                    AppSpace.page,
                    0,
                    AppSpace.page,
                    12,
                  ),
                  child: Text(
                    '暂无应用内备份，可选择 ZIP 或加密备份（.xiaoji）。',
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
                label: '选择备份文件',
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

/// 来源选择行：整行可点。
class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.label,
    required this.onTap,
    this.icon,
  });

  final String label;
  final IconData? icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final AppColors colors = AppColors.of(context);
    return AppPressable(
      onTap: onTap,
      pressedColor: AppPress.overlay(context),
      pressedScale: 1,
      pressedOpacity: 1,
      child: Container(
        constraints: const BoxConstraints(minHeight: AppSize.actionRow),
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
        alignment: Alignment.centerLeft,
        child: Row(
          children: <Widget>[
            if (icon != null) ...<Widget>[
              Icon(icon, size: AppIcon.action, color: colors.secondary),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                    fontSize: AppFontSize.summary, color: colors.text),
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
class _Hairline extends StatelessWidget {
  const _Hairline({required this.colors});

  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 0.5,
      margin: const EdgeInsets.only(left: AppSpace.lg),
      color: colors.divider,
    );
  }
}

/// 备份口令输入弹层。
///
/// [creating] 为 true 时输入两次（设置新口令），false 时输入一次（恢复）。
/// 口令只在内存里交给原生加密，不写入任何文件；外置备份需要的副本
/// 由 Keystore 封存（见 NoteSettings.backupPasswordSealed）。
/// 返回 null 表示用户取消。
class _BackupEntryRow extends StatelessWidget {
  const _BackupEntryRow({required this.entry, required this.onTap});

  final BackupEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final AppColors colors = AppColors.of(context);
    return AppPressable(
      onTap: onTap,
      pressedColor: AppPress.overlay(context),
      pressedScale: 1,
      pressedOpacity: 1,
      child: Container(
        constraints: const BoxConstraints(minHeight: AppSize.actionRow),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.lg,
          vertical: 8,
        ),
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
                    formatEditorTime(entry.time),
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
        padding: EdgeInsets.only(bottom: keyboard),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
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
                textInputAction: widget.creating
                    ? TextInputAction.next
                    : TextInputAction.done,
                onSubmitted: widget.creating ? null : (_) => _submit(),
                style: TextStyle(
                  fontSize: AppFontSize.body,
                  height: 1.3,
                  color: colors.text,
                ),
                decoration: appFieldDecoration(context, hintText: '备份口令'),
              ),
              if (widget.creating) ...<Widget>[
                const SizedBox(height: 10),
                TextField(
                  controller: _confirm,
                  obscureText: true,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submit(),
                  style: TextStyle(
                    fontSize: AppFontSize.body,
                    height: 1.3,
                    color: colors.text,
                  ),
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
      ),
    );
  }
}
