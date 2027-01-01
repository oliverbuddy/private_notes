import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;

import '../data/backup_service.dart';
import '../data/note_repository.dart';
import '../security/security_service.dart';
import '../security/unlock.dart';
import '../theme/app_theme.dart';
import '../ui/action_sheet.dart';
import '../ui/app_icon_button.dart';
import '../ui/app_list.dart';
import '../ui/content_frame.dart';
import '../ui/show_sheet.dart';
import '../ui/snack.dart';
import '../util/backup_crypto.dart';
import '../util/date_format.dart';
import '../util/native_zip.dart';
import 'backup_sheets.dart';

class BackupPage extends StatefulWidget {
  const BackupPage({super.key, required this.repository});

  final NoteRepository repository;

  @override
  State<BackupPage> createState() => _BackupPageState();
}

enum _FolderAction { choose, encrypt, retry, disable }

class _BackupPageState extends State<BackupPage> {
  NoteRepository get repository => widget.repository;
  int get _lockedCount => repository.notes.where((note) => note.locked).length;
  DateTime? _lastBackup;
  String? _operation;

  @override
  void initState() {
    super.initState();
    _refreshLastBackup();
  }

  Future<void> _refreshLastBackup() async {
    final time = await repository.lastBackupTime();
    if (mounted) setState(() => _lastBackup = time);
  }

  void _notify(String text) {
    if (mounted) showSnack(context, message: text);
  }

  Future<void> _run(String label, Future<void> Function() action) {
    return repository.runBackupAction(() async {
      setState(() => _operation = label);
      try {
        await action();
      } on BackupPasswordException catch (error) {
        _notify(error.message);
      } on BackupSpaceException catch (error) {
        _notify(error.message);
      } on BackupCorruptException catch (error) {
        _notify(error.message);
      } on PlatformException catch (error) {
        _notify('$label失败：${error.message ?? error.code}');
      } catch (error) {
        _notify('$label失败：$error');
      } finally {
        if (mounted) setState(() => _operation = null);
      }
    });
  }

  Future<void> _backupNow() async {
    await repository.createBackupNow();
    await _refreshLastBackup();
    _notify('已保存应用内备份');
  }

  Future<void> _importMarkdown() async {
    final picked = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: ['md', 'markdown', 'txt'],
    );
    if (picked == null || !mounted) return;
    final paths =
        picked.paths.whereType<String>().where((path) => path.isNotEmpty);
    if (paths.isEmpty) {
      _notify('没有读取到可用文件');
      return;
    }
    final result = await repository.importMarkdownFiles(paths);
    _notify([
      '已导入 ${result.imported} 篇',
      if (result.renamed > 0) '${result.renamed} 篇因 ID 重复新建',
      if (result.skipped > 0) '跳过 ${result.skipped} 个',
      '文内图片不会自动导入',
    ].join('，'));
  }

  String _folderStatus() {
    if (repository.externalBackupRunning) return '备份中…';
    if (repository.lastExternalBackupError != null) return '上次失败，点此重试';
    final at = repository.lastExternalBackupTime;
    final folder = backupFolderLabel(repository.settings.externalBackupUri);
    return at == null ? folder : '$folder · ${formatListTime(at)}';
  }

  Future<void> _manageFolder() async {
    final settings = repository.settings;
    final enabled = settings.externalBackupUri != null;
    final encrypted = settings.backupEncrypted;
    final choice = await showXiaojiActionSheet<_FolderAction>(
      context: context,
      title:
          enabled ? backupFolderLabel(settings.externalBackupUri) : '自动备份到文件夹',
      actions: [
        if (enabled)
          const SheetAction(
              value: _FolderAction.retry,
              label: '立即备份到文件夹',
              icon: Icons.save_alt_rounded),
        SheetAction(
          value: _FolderAction.choose,
          label: enabled
              ? '更换文件夹'
              : encrypted
                  ? '选择文件夹（已加密）'
                  : '选择文件夹（明文 ZIP）',
          icon: Icons.folder_open_rounded,
        ),
        SheetAction(
          value: _FolderAction.encrypt,
          label: encrypted
              ? '关闭口令加密'
              : enabled
                  ? '开启口令加密'
                  : '设置口令并选择文件夹',
          icon:
              encrypted ? Icons.lock_open_rounded : Icons.lock_outline_rounded,
        ),
        if (enabled)
          const SheetAction(
              value: _FolderAction.disable,
              label: '关闭自动备份',
              destructive: true,
              icon: Icons.pause_circle_outline),
      ],
    );
    if (choice == null || !mounted) return;
    if (choice == _FolderAction.disable) {
      await repository.updateSettings(
          repository.settings.copyWith(clearExternalBackup: true));
      _notify('已关闭文件夹自动备份');
      return;
    }
    if (choice == _FolderAction.encrypt && encrypted) {
      final ok = await showXiaojiConfirmSheet(
        context: context,
        title: '关闭口令加密？',
        message: '之后写入文件夹的备份将是明文 ZIP，已有加密文件不变。',
        confirmLabel: '关闭加密',
      );
      if (ok != true || !mounted) return;
      await repository.updateSettings(repository.settings
          .copyWith(backupEncrypted: false, clearBackupPassword: true));
      _notify('已关闭口令加密');
      return;
    }
    String? sealed;
    if (choice == _FolderAction.encrypt) {
      final password = await showBackupPasswordSheet(context, creating: true);
      if (password == null || !mounted) return;
      try {
        sealed = await const SecurityService().sealText(password);
      } catch (_) {
        // 系统密钥不可用时不能假装开启成功：明确告知，设置保持原样。
        if (mounted) _notify('无法启用口令加密：系统密钥暂不可用，请稍后重试');
        return;
      }
      if (!mounted) return;
    }
    String? uri;
    if (!enabled || choice == _FolderAction.choose) {
      uri = await pickBackupDirectory();
      if (uri == null || !mounted) return;
    }
    if (uri != null || sealed != null) {
      await repository.updateSettings(repository.settings.copyWith(
        externalBackupUri: uri,
        backupEncrypted: sealed != null || encrypted,
        backupPasswordSealed: sealed,
      ));
    }
    final at = await repository.runExternalBackup(force: true);
    _notify(at == null
        ? '备份失败：${repository.lastExternalBackupError ?? '请稍后重试'}'
        : '已备份到所选文件夹');
  }

  Future<String?> _pickRestoreSource() async {
    final backups = await repository.listBackups();
    if (!mounted) return null;
    final source = await showRestoreSourceMenu(context, backups: backups);
    if (source != pickBackupFileSentinel || !mounted) return source;
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip', 'xiaoji'],
      withData: false,
    );
    if (picked == null) return null;
    final path = picked.files.single.path;
    if (path == null) _notify('无法读取所选文件');
    return path;
  }

  Future<void> _restoreBackup() async {
    final source = await _pickRestoreSource();
    if (source == null || !mounted) return;
    final backup = repository.store.backup;
    File? decrypted;
    try {
      if (await isEncryptedBackup(source)) {
        if (!mounted) return;
        final password =
            await showBackupPasswordSheet(context, creating: false);
        if (password == null || !mounted) return;
        decrypted = await backup.createTempExportFile('restore-decoded.zip');
        await decryptBackupFile(
            sourcePath: source, targetPath: decrypted.path, password: password);
      }
      final path = decrypted?.path ?? source;
      final summary = await backup.inspectBackupFile(path);
      if (!mounted) return;
      if (summary.noteCount == 0) {
        _notify('没有可恢复的笔记，现有数据未改动');
        return;
      }
      final confirmed = await showXiaojiConfirmSheet(
        context: context,
        title: '替换当前笔记与附件？',
        message: '${summary.label}\n\n'
            '当前 ${repository.notes.length} 篇笔记及附件将整体替换，备份之外的内容不会保留。'
            '恢复前会自动保存当前快照，可在「从备份恢复」中找回。',
        confirmLabel: '确认恢复',
        destructive: true,
      );
      if (confirmed != true || !mounted) return;
      final (restored, _) = await repository.restoreFromZipFile(path);
      await _refreshLastBackup();
      _notify(restored == 0 ? '没有可恢复的笔记，现有数据未改动' : '已恢复 $restored 篇笔记及附件');
    } finally {
      if (decrypted != null) {
        try {
          if (await decrypted.exists()) await decrypted.delete();
        } on FileSystemException {
          // 启动维护清理残留的临时文件。
        }
      }
    }
  }

  Future<void> _exportAll() async {
    final options =
        await showBackupExportOptionsSheet(context, lockedCount: _lockedCount);
    if (options == null || !mounted) return;
    if (options.includeLocked) {
      final ok = await verifyIdentity(context,
          repository: repository, reason: '导出锁定笔记（明文）');
      if (!ok || !mounted) return;
    }
    String? password;
    if (options.encrypt) {
      password = await showBackupPasswordSheet(context, creating: true);
      if (password == null || !mounted) return;
    }
    final backup = repository.store.backup;
    String? saved;
    try {
      saved = await backup.exportToFile(
          includeLocked: options.includeLocked, password: password);
    } on MissingPluginException {
      if (password != null || options.includeLocked) {
        _notify('当前环境不支持加密或导出锁定笔记');
        return;
      }
      final bytes = await backup.buildExportZip(
        excludeNoteIds: repository.notes
            .where((note) => note.locked)
            .map((note) => note.id)
            .toSet(),
      );
      saved = await FilePicker.platform.saveFile(
        fileName: 'xiaoji-export-${formatExportStamp(DateTime.now())}.zip',
        type: FileType.custom,
        allowedExtensions: ['zip'],
        bytes: bytes,
      );
    }
    if (saved != null) {
      _notify(password == null ? '已导出到所选位置' : '已导出加密备份，请保管好口令');
    }
  }

  Future<void> _showInfo() {
    return showXiaojiSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('备份说明',
                  style: AppText.sheetTitle
                      .copyWith(color: AppColors.of(context).text)),
              const SizedBox(height: 12),
              Text(
                '应用内备份包含锁定笔记的密文，仅能在本机密钥仍有效时读取。卸载或清除数据会删除本机备份。\n\n'
                '自动备份到文件夹不含锁定笔记。换机时请用「导出到文件」，按需包含锁定笔记并设置口令。\n\n'
                '应用内保留自动备份 ${BackupPolicy.autoKeep} 份、手动备份 ${BackupPolicy.manualKeep} 份、恢复前快照 ${BackupPolicy.preRestoreKeep} 份。文件夹保留最近 ${BackupPolicy.externalKeep} 份。\n\n'
                '恢复会整体替换笔记与附件，不影响回收站、历史版本和设置。',
                style: AppText.body.copyWith(
                    color: AppColors.of(context).secondary, height: 1.5),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: repository,
      builder: (context, _) {
        final colors = AppColors.of(context);
        final settings = repository.settings;
        final enabled = settings.externalBackupUri != null;
        final busy = repository.backupBusy;
        final last = _lastBackup;
        final lockedCount = _lockedCount;
        final status = repository.lastBackupError ??
            (last == null ? '尚无备份' : '最近备份 · ${formatEditorTime(last)}');
        return PopScope(
          canPop: _operation == null,
          child: Scaffold(
            backgroundColor: colors.pageAlt,
            body: SafeArea(
              child: Column(
                children: [
                  ContentFrame(
                    child: Row(children: [
                      const AppBackButton(),
                      // 与设置/关于/标签管理一致：点标题也能返回。
                      Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => Navigator.of(context).maybePop(),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 11,
                            ),
                            child: Text('备份与恢复',
                                style: AppText.sheetTitle
                                    .copyWith(color: colors.text)),
                          ),
                        ),
                      ),
                      AppIconButton(
                          icon: Icons.info_outline_rounded,
                          tooltip: '备份说明',
                          onTap: _showInfo),
                    ]),
                  ),
                  if (busy)
                    LinearProgressIndicator(minHeight: 2, color: colors.accent),
                  Expanded(
                    child: ContentFrame(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(
                            AppSpace.page, 8, AppSpace.page, 32),
                        children: [
                          AppListSection(
                            header: '应用内备份',
                            footer: '卸载应用会删除本机备份，换机请先导出到文件。',
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(AppSpace.lg),
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Text(status, style: AppText.body.copyWith(
                                        color: repository.lastBackupError == null
                                            ? colors.text : colors.danger,
                                      )),
                                      const SizedBox(height: AppSpace.md),
                                      AppSheetButton(
                                        label: _operation == null
                                            ? '立即备份'
                                            : '$_operation中…',
                                        background: busy
                                            ? colors.surface2
                                            : colors.fabBackground,
                                        foreground: busy
                                            ? colors.secondary
                                            : colors.fabForeground,
                                        onTap: () => _run('备份', _backupNow),
                                      ),
                                    ]),
                              ),
                              AppListRow(
                                  label: '从备份恢复',
                                  value: '整库替换',
                                  chevron: true,
                                  onTap: busy
                                      ? null
                                      : () => _run('恢复', _restoreBackup)),
                            ],
                          ),
                          const SizedBox(height: AppSpace.lg),
                          AppListSection(
                            header: '自动备份',
                            footer: lockedCount > 0
                                ? '文件夹备份不含 $lockedCount 篇锁定笔记。'
                                : null,
                            children: [
                              AppListRow(
                                label: '自动备份到文件夹',
                                height:
                                    enabled ? AppSize.rowLarge : AppSize.row,
                                subtitle: enabled ? _folderStatus() : null,
                                value: !enabled
                                    ? '未开启'
                                    : settings.backupEncrypted
                                        ? '已加密'
                                        : '明文 ZIP',
                                chevron: true,
                                onTap: busy
                                    ? null
                                    : () => _run('文件夹备份', _manageFolder),
                              ),
                            ],
                          ),
                          const SizedBox(height: AppSpace.lg),
                          AppListSection(
                            header: '换机与导入',
                            children: [
                              AppListRow(
                                  label: '导出到文件',
                                  value: '换机或归档',
                                  chevron: true,
                                  onTap: busy
                                      ? null
                                      : () => _run('导出', _exportAll)),
                              AppListRow(
                                  label: '导入 Markdown',
                                  value: '仅添加文本',
                                  chevron: true,
                                  onTap: busy
                                      ? null
                                      : () => _run('导入', _importMarkdown)),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
