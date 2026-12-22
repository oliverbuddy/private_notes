import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;

import '../data/backup_service.dart';
import '../data/note_repository.dart';
import '../data/note_store.dart';
import '../models/note.dart';
import '../models/note_settings.dart';
import '../security/security_service.dart';
import '../security/unlock.dart';
import '../theme/app_theme.dart';
import '../ui/app_icon_button.dart';
import '../ui/app_list.dart';
import '../ui/content_frame.dart';
import '../ui/show_sheet.dart';
import '../ui/snack.dart';
import '../util/backup_crypto.dart';
import '../util/date_format.dart';
import '../util/native_zip.dart';
import 'backup_sheets.dart';

/// 备份与恢复独立页面：主操作、自动备份与数据说明分开呈现。
class BackupPage extends StatefulWidget {
  const BackupPage({super.key, required this.repository});

  final NoteRepository repository;

  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  NoteRepository get repository => widget.repository;
  DateTime? _lastBackup;
  bool _backingUp = false;
  bool _exporting = false;
  bool _importingMarkdown = false;

  @override
  void initState() {
    super.initState();
    _refreshLastBackup();
  }

  Future<void> _refreshLastBackup() async {
    final time = await repository.lastBackupTime();
    if (mounted) {
      setState(() => _lastBackup = time);
    }
  }

  /// 从系统文件选择器导入外部 `.md`。
  ///
  /// 只读文本：Android 10+ 走 SAF 返回的临时副本，不需要申请存储权限。
  Future<void> _importMarkdown() async {
    if (_importingMarkdown) {
      return;
    }
    FilePickerResult? picked;
    try {
      picked = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        type: FileType.custom,
        allowedExtensions: <String>['md', 'markdown', 'txt'],
      );
    } on MissingPluginException {
      _showSnack('当前平台不支持选择文件');
      return;
    } catch (error) {
      _showSnack('无法打开文件选择器：$error');
      return;
    }
    if (picked == null || !mounted) {
      return;
    }
    final List<String> paths = <String>[
      for (final PlatformFile file in picked.files)
        if (file.path != null && file.path!.isNotEmpty) file.path!,
    ];
    if (paths.isEmpty) {
      _showSnack('没有读取到可用文件');
      return;
    }
    setState(() => _importingMarkdown = true);
    try {
      final MarkdownImportResult result =
          await repository.importMarkdownFiles(paths);
      if (!mounted) {
        return;
      }
      final List<String> parts = <String>['已导入 ${result.imported} 篇'];
      if (result.renamed > 0) {
        parts.add('${result.renamed} 篇因 id 重复新建');
      }
      if (result.skipped > 0) {
        parts.add('跳过 ${result.skipped} 个');
      }
      _showSnack('${parts.join('，')}；文内图片不会自动导入');
    } catch (error) {
      if (mounted) {
        _showSnack('导入失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _importingMarkdown = false);
      }
    }
  }

  /// 弹层里的自动备份状态：开启时显示最近一次成功时间或失败原因。
  String _autoBackupStatusText() {
    if (repository.externalBackupRunning) {
      return '备份中…';
    }
    if (repository.lastExternalBackupError != null) {
      return '上次失败';
    }
    final DateTime? at = repository.lastExternalBackupTime;
    return at == null ? '尚未备份' : '上次 ${formatListTime(at)}';
  }

  bool _restoring = false;

  /// 立即生成一份应用私有备份（不进系统相册/云备份）。
  Future<void> _backupNow() async {
    if (_backingUp) {
      return;
    }
    setState(() => _backingUp = true);
    try {
      await repository.createBackupNow();
      await _refreshLastBackup();
      if (!mounted) {
        return;
      }
      _showSnack('已备份到应用私有目录');
    } catch (error) {
      if (!mounted) {
        return;
      }
      // 空间不足单独说明：用户知道该清什么，而不是一句「失败」。
      _showSnack(
        error is BackupSpaceException ? error.message : '备份失败：$error',
      );
    } finally {
      if (mounted) {
        setState(() => _backingUp = false);
      }
    }
  }

  /// 选择文件夹并立刻导出一次：用户选完就能看到结果，不用再点一次。
  Future<void> _chooseExternalBackupFolder() async {
    String? uri;
    try {
      uri = await pickBackupDirectory();
    } on MissingPluginException {
      _showSnack('当前平台不支持选择文件夹');
      return;
    } catch (error) {
      _showSnack('无法打开文件夹选择器：$error');
      return;
    }
    if (uri == null || !mounted) {
      return; // 用户取消
    }
    await repository.updateSettings(
      repository.settings.copyWith(externalBackupUri: uri),
    );
    await _exportToFolder();
  }

  /// 开启 / 关闭外置备份的口令加密。
  ///
  /// 开启时立刻设口令并马上重跑一次备份，让用户当场拿到一份加密包；
  /// 关闭时清掉 Keystore 密文，提示下一次备份是明文。
  Future<void> _toggleBackupEncryption() async {
    final NoteSettings settings = repository.settings;
    if (settings.backupEncrypted) {
      await repository.updateSettings(
        settings.copyWith(backupEncrypted: false, clearBackupPassword: true),
      );
      if (mounted) {
        _showSnack('已关闭加密，下次备份是明文 zip');
      }
      return;
    }
    final String? password =
        await showBackupPasswordSheet(context, creating: true);
    if (password == null || !mounted) {
      return;
    }
    String sealed;
    try {
      // 自动备份需要口令时不能再让用户输入一次，只能存「Keystore 封存的密文」。
      sealed = await const SecurityService().sealText(password);
    } catch (error) {
      if (mounted) {
        _showSnack('无法保存口令：$error');
      }
      return;
    }
    await repository.updateSettings(
      settings.copyWith(backupEncrypted: true, backupPasswordSealed: sealed),
    );
    if (!mounted) {
      return;
    }
    if (repository.settings.externalBackupUri == null) {
      _showSnack('已开启加密，选择文件夹后按加密方式备份');
      return;
    }
    await _exportToFolder();
  }

  /// 立即把导出包写进外置目录（强制，忽略 24 小时间隔）。
  Future<void> _exportToFolder() async {
    final DateTime? at = await repository.runExternalBackup(force: true);
    if (!mounted) {
      return;
    }
    if (at != null) {
      _showSnack('已备份到所选文件夹');
      return;
    }
    final String? error = repository.lastExternalBackupError;
    if (error != null) {
      _showSnack('备份失败：$error');
    }
  }

  /// 从备份恢复：先选来源（应用内备份 / 系统文件）→ 确认覆盖 → 执行。
  ///
  /// 应用内备份在私有目录，系统文件管理器看不到，必须在这里列出来 ——
  /// 否则「立即备份」「每日自动备份」永远没有恢复入口。
  Future<void> _restoreBackup() async {
    final String? source = await _pickRestoreSource();
    if (source == null || !mounted) {
      return;
    }

    String? path = source == pickBackupFileSentinel ? null : source;
    if (source == pickBackupFileSentinel) {
      // 只取路径，不把 zip 读进内存（大备份会 OOM）。
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: <String>['zip', 'xiaoji'],
        withData: false,
      );
      path = picked?.files.single.path;
      if (!mounted) {
        return;
      }
      if (path == null) {
        if (picked != null) {
          _showSnack('无法读取所选文件');
        }
        return; // 用户取消
      }
    }
    final String backupPath = path!;

    File? decrypted;
    try {
      // 1. 加密包先要口令：解密到临时 zip，后续流程与明文包完全一致。
      if (await isEncryptedBackup(backupPath)) {
        if (!mounted) {
          return;
        }
        final String? password =
            await showBackupPasswordSheet(context, creating: false);
        if (password == null || !mounted) {
          return;
        }
        try {
          decrypted = await repository.store.backup
              .createTempExportFile('restore-decoded.zip');
          await decryptBackupFile(
            sourcePath: backupPath,
            targetPath: decrypted.path,
            password: password,
          );
        } on BackupPasswordException catch (error) {
          if (mounted) {
            _showSnack(error.message);
          }
          return;
        } on MissingPluginException {
          if (mounted) {
            _showSnack('当前环境不支持解密备份');
          }
          return;
        }
        path = decrypted.path;
      }
      final String restorePath = path;

      // 2. 先读摘要再确认：让用户看到「恢复的是哪一天、多少篇」，
      //    而不是盲点一个「恢复」。旧包没有 manifest 时按条目计数。
      BackupSummary summary;
      try {
        summary = await repository.store.backup.inspectBackupFile(restorePath);
      } catch (_) {
        // 摘要读不出来不阻止恢复（例如包被第三方工具重新压缩过）。
        summary = const BackupSummary(noteCount: 0, assetCount: 0);
      }
      if (!mounted) {
        return;
      }
      final bool? confirmed = await showXiaojiConfirmSheet(
        context: context,
        title: '从备份恢复？',
        message: _restoreConfirmMessage(summary),
        confirmLabel: '恢复',
      );
      if (confirmed != true || !mounted) {
        return;
      }

      setState(() => _restoring = true);
      // 整库快照恢复：先强制留一份当前数据；恢复出错时用这份快照可完整回滚。
      await repository.store.backup.createPreRestoreSnapshot();
      await _refreshLastBackup();
      final (int restored, int skipped) = await _restoreFromPath(restorePath);
      if (!mounted) {
        return;
      }
      await _showRestoreResult(restored, skipped);
    } on PlatformException catch (error) {
      // 原生侧的空间预检/坏包提示已经是给用户看的中文，直接展示，
      // 不要把「PlatformException(no_space, ...)」这种原文丢给用户。
      if (mounted) {
        _showSnack('恢复失败：${error.message ?? error.code}');
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      _showSnack('恢复失败：$error');
    } finally {
      try {
        if (decrypted != null && await decrypted.exists()) {
          await decrypted.delete();
        }
      } catch (_) {
        // 解密出的临时 zip 是明文数据，删不掉交给 cleanTempDir 兜底。
      }
      if (mounted && _restoring) {
        setState(() => _restoring = false);
      }
    }
  }

  /// 恢复确认文案：摘要 + 整库替换语义 + 自动快照与失败保护。
  String _restoreConfirmMessage(BackupSummary summary) {
    final String header = summary.hasManifest
        ? '备份信息：${summary.label}'
        : '旧版备份（无摘要）：${summary.label}';
    return '$header\n\n'
        '将用这份备份整体替换当前全部笔记与附件；备份之后新建的笔记会消失，'
        '但恢复前会自动留一份当前快照，可再恢复回来。'
        '回收站与历史版本不受影响；恢复失败不会改动现有数据。';
  }

  /// 原生流式恢复；桌面/测试环境没有原生通道时回退到内存版。
  Future<(int, int)> _restoreFromPath(String path) async {
    try {
      return await repository.restoreFromZipFile(path);
    } on MissingPluginException {
      return await repository.restoreFromZip(await File(path).readAsBytes());
    }
  }

  /// 选择恢复来源：应用内备份列表 + 「从 zip 文件选择…」。
  Future<String?> _pickRestoreSource() async {
    final List<BackupEntry> backups = await repository.listBackups();
    if (!mounted) {
      return null;
    }
    return showRestoreSourceMenu(context, backups: backups);
  }

  Future<void> _showRestoreResult(int restored, int skipped) {
    return showXiaojiSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) {
        final sheetColors = AppColors.of(sheetContext);
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  restored == 0 ? '没有可恢复的内容' : '恢复完成',
                  style: AppText.sheetTitle.copyWith(color: sheetColors.text),
                ),
                const SizedBox(height: 8),
                Text(
                  restored == 0
                      // 选错文件（普通 zip / 别的 App 的备份）时不能报「成功」，
                      // 否则用户会以为数据已经回来了。
                      ? '这个文件里没有小记，可能选错了备份。现有笔记没有被改动。'
                      : skipped == 0
                          ? '已恢复 $restored 篇小记，并整体替换了附件。'
                          : '恢复了 $restored 篇小记和附件，$skipped 篇文件损坏已跳过。',
                  style: TextStyle(
                    fontSize: AppFontSize.hint,
                    color: sheetColors.secondary,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 导出全部：原生流式打包 → 系统「另存为」。
  ///
  /// 全程不把 zip 读进 Dart 内存：写入 Xiaoji/tmp 的临时文件，再用
  /// SAF 流式复制到用户选的位置；完成后删掉临时文件。
  ///
  /// 有锁定笔记时先问一次：默认排除（密文换机也解不开），
  /// 也可选「包含锁定笔记（明文）」—— 后者必须先验证身份。
  Future<void> _exportAll() async {
    final BackupExportOptions? options = await showBackupExportOptionsSheet(
      context,
      lockedCount: repository.notes.where((Note note) => note.locked).length,
    );
    if (options == null || !mounted) {
      return;
    }
    final bool includeLocked = options.includeLocked;
    if (includeLocked) {
      final bool ok = await verifyIdentity(
        context,
        repository: repository,
        reason: '导出锁定笔记（明文）',
      );
      if (!ok || !mounted) {
        return;
      }
    }
    String? password;
    if (options.encrypt) {
      password = await showBackupPasswordSheet(context, creating: true);
      if (password == null || !mounted) {
        return;
      }
    }

    setState(() => _exporting = true);
    File? temp;
    File? cipherTemp;
    try {
      final stamp = formatExportStamp(DateTime.now());
      final bool encrypt = password != null;
      final name =
          'xiaoji-export-$stamp${encrypt ? encryptedBackupExtension : '.zip'}';
      temp = await repository.store.backup
          .createTempExportFile('xiaoji-export-$stamp.zip');
      await repository.store.backup.buildExportZipToFile(
        temp.path,
        includeLocked: includeLocked,
        encrypt: encrypt,
      );
      File upload = temp;
      if (encrypt) {
        cipherTemp = await repository.store.backup.createTempExportFile(
            'xiaoji-export-$stamp$encryptedBackupExtension');
        await encryptBackupFile(
          sourcePath: temp.path,
          targetPath: cipherTemp.path,
          password: password,
        );
        upload = cipherTemp;
      }
      final saved = await saveFileToUser(
        sourcePath: upload.path,
        fileName: name,
        // 加密包不是 zip：用通用二进制类型，避免被当压缩包打开。
        mimeType: encrypt ? 'application/octet-stream' : null,
      );
      if (!mounted || saved == null) {
        return; // 用户取消
      }
      await _showExportResult(
        encrypt
            ? '导出文件已保存到：\n$saved\n\n文件已用口令加密（.xiaoji），'
                '恢复时需要输入同一口令。'
            : '导出文件已保存到：\n$saved',
      );
    } on MissingPluginException {
      // 桌面/测试环境没有原生通道：退回内存版 + FilePicker。
      await _exportWithFilePicker(
        includeLocked: includeLocked,
        encrypted: password != null,
      );
    } catch (error) {
      if (!mounted) {
        return;
      }
      _showSnack('导出失败：$error');
    } finally {
      for (final File? file in <File?>[temp, cipherTemp]) {
        try {
          if (file != null && await file.exists()) {
            await file.delete();
          }
        } catch (_) {
          // 临时文件删不掉不影响导出结果。
        }
      }
      if (mounted) {
        setState(() => _exporting = false);
      }
    }
  }

  /// 内存版导出（仅原生通道不可用的桌面/测试环境）。
  ///
  /// 与主通道保持同样的隐私语义：默认排除锁定笔记；这里没有原生解密
  /// 能力，选「明文导出」只能把密文原样带出，并在结果里明确说明。
  Future<void> _exportWithFilePicker({
    required bool includeLocked,
    required bool encrypted,
  }) async {
    if (encrypted) {
      // 没有原生加密通道的桌面/测试环境：宁可失败，也不能把
      // 用户以为「已经加密」的明文 zip 存出去。
      _showSnack('当前环境不支持口令加密导出');
      return;
    }
    try {
      final excludeIds = includeLocked
          ? const <String>{}
          : repository.notes
              .where((Note note) => note.locked)
              .map((Note note) => note.id)
              .toSet();
      final data = await repository.store.backup.buildExportZip(
        excludeNoteIds: excludeIds,
      );
      final stamp = formatExportStamp(DateTime.now());
      final saved = await FilePicker.platform.saveFile(
        fileName: 'xiaoji-export-$stamp.zip',
        type: FileType.custom,
        allowedExtensions: <String>['zip'],
        bytes: data,
      );
      if (!mounted || saved == null) {
        return;
      }
      await _showExportResult(
        '导出文件已保存到：\n$saved'
        '${includeLocked ? '\n\n当前环境不支持解密，锁定笔记以密文保留。' : ''}',
      );
    } catch (error) {
      if (mounted) {
        _showSnack('导出失败：$error');
      }
    }
  }

  Future<void> _showExportResult(String message) {
    return showXiaojiSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) =>
          _ExportResultSheet(message: message),
    );
  }


  void _showSnack(String text) {
    showSnack(context, message: text);
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final settings = repository.settings;
    final autoEnabled = settings.externalBackupUri != null;
    final lockedCount = repository.notes.where((Note note) => note.locked).length;
    return Scaffold(
      backgroundColor: colors.pageAlt,
      body: SafeArea(
        child: ListenableBuilder(
          listenable: repository,
          builder: (BuildContext context, Widget? child) => Column(
            children: <Widget>[
              ContentFrame(
                child: SizedBox(
                  height: AppSize.navBar,
                  child: Row(
                    children: <Widget>[
                      const AppBackButton(),
                      Text('备份与恢复',
                          style: AppText.sheetTitle.copyWith(color: colors.text)),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: ContentFrame(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(AppSpace.page, 8,
                        AppSpace.page, 32),
                    children: <Widget>[
                      Container(
                        padding: const EdgeInsets.all(AppSpace.lg),
                        // 主操作卡与下面的分组卡同用 16 连续圆角 + 0.5 描边：
                        // 之前 8dp 普通圆角在深色下边界发糊、与分组卡不同族。
                        decoration: ShapeDecoration(
                          color: colors.page,
                          shape: AppShape.outlined(
                            AppRadius.card,
                            colors.hairline,
                          ),
                          shadows: AppShadow.card,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            Text('最近备份',
                                style: AppText.caption
                                    .copyWith(color: colors.tertiary)),
                            const SizedBox(height: 4),
                            Text(
                              _lastBackup == null
                                  ? '尚无备份'
                                  : formatListTime(_lastBackup!),
                              style: AppText.body
                                  .copyWith(color: colors.text),
                            ),
                            const SizedBox(height: AppSpace.lg),
                            AppSheetButton(
                              label: _backingUp ? '备份中…' : '立即备份',
                              background: colors.fabBackground,
                              foreground: colors.fabForeground,
                              onTap: () {
                                if (!_backingUp) {
                                  _backupNow();
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 24),
                      AppListSection(
                        header: '自动备份',
                        children: <Widget>[
                          AppListRow(
                            label: '自动备份到文件夹',
                            value: autoEnabled ? '已开启' : '未开启',
                            onTap: repository.externalBackupRunning
                                ? null
                                : () => autoEnabled
                                    ? _disableAutoBackup()
                                    : _chooseExternalBackupFolder(),
                          ),
                          if (autoEnabled) ...<Widget>[
                            AppListRow(
                              label: '备份文件夹',
                              value: backupFolderLabel(settings.externalBackupUri),
                              chevron: true,
                              onTap: _chooseExternalBackupFolder,
                            ),
                            AppListRow(
                              label: '加密备份包',
                              value: settings.backupEncrypted ? '已开启' : '明文',
                              onTap: _toggleBackupEncryption,
                            ),
                            AppListRow(
                              label: '备份状态',
                              value: _autoBackupStatusText(),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 24),
                      AppListSection(
                        header: '恢复与迁移',
                        children: <Widget>[
                          AppListRow(
                            label: '从备份恢复',
                            value: '整体替换当前笔记与附件',
                            chevron: true,
                            onTap: _restoring ? null : _restoreBackup,
                          ),
                          AppListRow(
                            label: '导出到文件',
                            value: '换机或归档',
                            chevron: true,
                            onTap: _exporting ? null : _exportAll,
                          ),
                          AppListRow(
                            label: '导入 Markdown',
                            value: '不含图片',
                            chevron: true,
                            onTap: _importingMarkdown ? null : _importMarkdown,
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      _buildDataNotes(colors, lockedCount),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDataNotes(AppColors colors, int lockedCount) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(left: AppSpace.lg, bottom: 6),
          child: Text('数据说明',
              style: AppText.caption.copyWith(
                color: colors.secondary,
                letterSpacing: 0.2,
              )),
        ),
        // 说明收进带 0.5 描边的卡片：与上面的分组卡片同一种「浮起来」的
        // 层次，不再是一段散落在页底上的脚注。
        Container(
          decoration: ShapeDecoration(
            color: colors.page,
            shape: AppShape.outlined(AppRadius.card, colors.hairline),
            shadows: AppShadow.card,
          ),
          padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _note(colors, '存放位置',
                  '数据与备份都在本机，卸载会一起删除；换机请「导出到文件」。'),
              if (lockedCount > 0)
                _note(colors, '锁定笔记',
                    '外置备份与默认导出不含；应用内备份只含密文，卸载后无法解密。'),
              _note(colors, '保留策略',
                  '自动 2 份 / 手动 3 份 / 恢复前快照 3 份，外置 3 份。'),
            ],
          ),
        ),
      ],
    );
  }

  Widget _note(AppColors colors, String title, String body) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpace.lg, 6, AppSpace.lg, 6),
      child: Text(
        '$title：$body',
        style: AppText.caption.copyWith(color: colors.tertiary),
      ),
    );
  }

  Future<void> _disableAutoBackup() async {
    await repository.updateSettings(
      repository.settings.copyWith(clearExternalBackup: true),
    );
    if (mounted) {
      _showSnack('已关闭自动备份');
    }
  }
}

/// 备份结果弹层：标题 + 多行说明 + 单个「好」按钮。
class _ExportResultSheet extends StatelessWidget {
  const _ExportResultSheet({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('备份文件已保存',
                style: AppText.sheetTitle.copyWith(color: colors.text)),
            const SizedBox(height: 8),
            Text(message,
                style: TextStyle(
                    fontSize: AppFontSize.labelLg,
                    height: 1.7,
                    color: colors.secondary)),
            const SizedBox(height: 20),
            AppSheetButton(
              label: '好',
              background: colors.surface2,
              foreground: colors.accent,
              onTap: () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ),
    );
  }
}
