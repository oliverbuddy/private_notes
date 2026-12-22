import 'package:flutter/material.dart';

import '../data/note_repository.dart';
import '../data/note_store.dart';
import '../models/note_settings.dart';
import '../security/unlock.dart';
import '../theme/app_theme.dart';
import '../ui/action_sheet.dart';
import '../ui/app_icon_button.dart';
import '../ui/app_list.dart';
import '../ui/content_frame.dart';
import '../ui/pressable.dart';
import '../ui/show_sheet.dart';
import '../ui/snack.dart';
import '../util/app_info.dart';
import '../util/date_format.dart';
import 'about_page.dart';
import 'backup_page.dart';
import 'trash_page.dart';

/// 设置页。
///
/// 三组：外观、安全、数据，底部一个「关于」入口。不做云同步入口 —— 本地优先。
/// 数据卡片只保留「备份与恢复」「回收站」「存储空间」三行：
/// 备份的自动/手动/导出/导入、恢复全部收进弹层，避免主界面出现多个看起来
/// 差不多的入口。标签管理在首页标签筛选弹层里（在哪里用就在哪里管）；
/// 自动锁定收进「应用锁」二级菜单。
/// 版本、许可、联系方式、数据与隐私说明、Markdown 语法速查都属于低频信息，
/// 收进独立的关于页，不打断分组节奏。
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.repository,
    this.openBackupOnStart = false,
  });

  final NoteRepository repository;

  /// 从主页「数据只存在本机」提示进来时为 true：首帧后直接展开备份菜单。
  final bool openBackupOnStart;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  NoteRepository get repository => widget.repository;

  /// 最近一次备份时间（自动/手动/恢复前快照都算）。
  DateTime? _lastBackup;

  /// 版本信息（从已安装的 APK 读取，异步拿，拿不到时显示占位符）。
  AppInfo? _appInfo;

  /// 存储占用（异步统计；null 表示还没算出来）。
  StorageUsage? _storage;

  /// 「清理未使用附件」进行中：防止重复点击。
  bool _cleaningAssets = false;

  /// 清理结果的一行反馈（显示在存储弹层里，避免被弹层挡住 SnackBar）。
  String? _storageHint;

  @override
  void initState() {
    super.initState();
    _refreshLastBackup();
    _loadAppInfo();
    _loadStorage();
    if (widget.openBackupOnStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _openBackupPage();
        }
      });
    }
  }

  Future<void> _loadAppInfo() async {
    final AppInfo? info = await loadAppInfo();
    if (mounted) {
      setState(() => _appInfo = info);
    }
  }

  Future<void> _refreshLastBackup() async {
    final time = await repository.lastBackupTime();
    if (mounted) {
      setState(() => _lastBackup = time);
    }
  }

  /// 统计各目录占用。失败时保持上一次的数据，不影响其它设置项。
  Future<void> _loadStorage() async {
    try {
      final StorageUsage usage = await repository.measureStorage();
      if (mounted) {
        setState(() => _storage = usage);
      }
    } catch (_) {
      // 忽略：目录被占用 / 权限异常时只是数字不准。
    }
  }

  String? _storageLabel() {
    final StorageUsage? usage = _storage;
    if (usage == null) {
      return '统计中…';
    }
    return '附件 ${_formatBytes(usage.assets)} · 回收站 '
        '${_formatBytes(usage.trash)}';
  }

  /// 「存储空间」弹层：看分类占用 + 清理未引用附件。
  ///
  /// 只保留三行大类（笔记与附件 / 回收站与历史版本 / 备份）：原来六行里
  /// 「搜索索引」是派生数据、用户无法处理，「历史版本」拆开也只是数字，
  /// 普通用户看的是「什么占地方、能不能清」。清理是低频维护动作，
  /// 降为次要按钮，不再占主色；关闭靠下拉/点空白，弹层里不重复放按钮。
  Future<void> _openStorage() async {
    _storageHint = null;
    await _loadStorage();
    if (!mounted) {
      return;
    }
    final StorageUsage? initial = _storage;
    if (initial == null) {
      _showSnack('暂时无法统计存储空间');
      return;
    }
    await showXiaojiSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            final AppColors colors = AppColors.of(context);
            final StorageUsage usage = _storage ?? initial;
            return SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Padding(
                      padding:
                          const EdgeInsets.symmetric(horizontal: AppSpace.lg),
                      child: Text(
                        '存储空间',
                        style: AppText.sheetTitle.copyWith(color: colors.text),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Padding(
                      padding:
                          const EdgeInsets.symmetric(horizontal: AppSpace.lg),
                      child: Text(
                        '合计 ${_formatBytes(usage.total)}',
                        style: AppText.caption.copyWith(color: colors.tertiary),
                      ),
                    ),
                    const SizedBox(height: 12),
                    AppListSection(
                      children: <Widget>[
                        AppListRow(
                          label: '笔记与附件',
                          value: _formatBytes(usage.notes + usage.assets),
                        ),
                        AppListRow(
                          label: '回收站与历史版本',
                          value: _formatBytes(usage.trash + usage.versions),
                        ),
                        AppListRow(
                          label: '备份',
                          value: _formatBytes(usage.backups),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                          AppSpace.lg, 12, AppSpace.lg, 0),
                      child: Text(
                        '附件是正文里引用的图片与文件；回收站内容保留 30 天，到期自动释放。'
                        '搜索索引等派生数据会自动重建，不单独统计。',
                        style: AppText.caption.copyWith(color: colors.tertiary),
                      ),
                    ),
                    if (_storageHint != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                            AppSpace.lg, 8, AppSpace.lg, 0),
                        child: Text(
                          _storageHint!,
                          style: AppText.caption.copyWith(color: colors.accent),
                        ),
                      ),
                    const SizedBox(height: 16),
                    Padding(
                      padding:
                          const EdgeInsets.symmetric(horizontal: AppSpace.lg),
                      child: AppSheetButton(
                        label: _cleaningAssets ? '清理中…' : '清理未使用附件',
                        // 低频维护动作：次要样式（浅底 + 主色文字），
                        // 不与「确认/恢复」这类主操作抢主色实心按钮。
                        background: colors.surface2,
                        foreground: colors.accent,
                        onTap: () async {
                          if (_cleaningAssets) {
                            return;
                          }
                          final bool updated = await _cleanUnusedAssets();
                          if (updated && context.mounted) {
                            setSheetState(() {});
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// 执行清理；返回 true 表示弹层里的数字需要刷新。
  Future<bool> _cleanUnusedAssets() async {
    final bool? confirmed = await showXiaojiConfirmSheet(
      context: context,
      title: '清理未使用附件？',
      message: '只删除没有任何笔记（含历史版本）引用的图片与文件。'
          '锁定笔记和回收站里的内容不会被清理。',
      confirmLabel: '清理',
    );
    if (confirmed != true || !mounted) {
      return false;
    }
    setState(() {
      _cleaningAssets = true;
      _storageHint = null;
    });
    try {
      final OrphanCleanupResult result = await repository.cleanUnusedAssets();
      await _loadStorage();
      if (!mounted) {
        return false;
      }
      final StringBuffer hint = StringBuffer();
      if (result.isEmpty) {
        hint.write('没有需要清理的附件');
      } else {
        hint.write('已清理 ${result.files} 个文件，释放 '
            '${_formatBytes(result.bytes)}');
      }
      if (result.lockedSkipped > 0) {
        hint.write('；跳过 ${result.lockedSkipped} 个锁定笔记目录');
      }
      setState(() => _storageHint = hint.toString());
      return true;
    } catch (error) {
      if (mounted) {
        setState(() => _storageHint = '清理失败：$error');
      }
      return true;
    } finally {
      if (mounted) {
        setState(() => _cleaningAssets = false);
      }
    }
  }

  /// 应用内备份或外置备份最近一次失败（设置页红点用）。
  bool get _backupFailed =>
      repository.lastBackupError != null ||
      repository.lastExternalBackupError != null;

  /// 「备份与恢复」行的状态文案。
  ///
  /// 自动备份失败时用户无从感知，这里把它摊到设置页上：失败 → 提示重试；
  /// 成功 → 显示最近一次备份时间；从未备份 → 明确说「尚无备份」。
  String _backupOverviewText() {
    if (repository.lastBackupError != null) {
      return '上次失败';
    }
    if (_lastBackup == null) {
      return '尚无备份';
    }
    return '上次 ${formatListTime(_lastBackup!)}';
  }

  Future<void> _openBackupPage() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => BackupPage(repository: repository),
      ),
    );
    await _refreshLastBackup();
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);

    return Scaffold(
      backgroundColor: colors.pageAlt,
      body: SafeArea(
        child: ListenableBuilder(
          listenable: repository,
          builder: (BuildContext context, Widget? child) {
            final settings = repository.settings;

            return Column(
              children: <Widget>[
                _buildHeader(context, colors),
                Expanded(
                  // 平板/宽屏上限宽居中（统一走 ContentFrame）
                  child: ContentFrame(
                    child: ListView(
                      physics: const BouncingScrollPhysics(
                        parent: AlwaysScrollableScrollPhysics(),
                      ),
                      padding: const EdgeInsets.fromLTRB(
                        AppSpace.page,
                        8,
                        AppSpace.page,
                        32,
                      ),
                      children: <Widget>[
                        AppListSection(
                          header: '外观',
                          children: <Widget>[
                            AppListRow(
                              label: '主题',
                              value: settings.theme.label,
                              chevron: true,
                              onTap: () => _pickTheme(context, settings),
                            ),
                            AppListRow(
                              label: '列表密度',
                              value: settings.density.label,
                              chevron: true,
                              onTap: () => _pickDensity(context, settings),
                            ),
                            AppListRow(
                              label: '排序方式',
                              value: settings.sortOrder.label,
                              chevron: true,
                              onTap: () => _pickSortOrder(context, settings),
                            ),
                          ],
                        ),
                        const SizedBox(height: 24),
                        AppListSection(
                          header: '安全',
                          children: <Widget>[
                            AppListRow(
                              label: '应用锁',
                              // 关闭时只显示状态；开启后把自动锁定时间带出来，
                              // 用户不必点进去才知道多久锁一次。
                              value: settings.lockEnabled
                                  ? '已开启 · ${_autoLockLabel(settings.autoLockSeconds)}'
                                  : '已关闭',
                              chevron: true,
                              onTap: () => _openAppLockSettings(settings),
                            ),
                            AppListRow(
                              // 只承诺实际做得到的事：锁定时 + 离开前台时遮住，
                              // 正常使用（前台未锁）仍然允许用户自己截屏。
                              label: '锁定时与后台禁止截屏',
                              value: settings.secureScreen ? '开' : '关',
                              chevron: true,
                              onTap: () => repository.updateSettings(
                                settings.copyWith(
                                  secureScreen: !settings.secureScreen,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 24),
                        AppListSection(
                          header: '数据',
                          children: <Widget>[
                            // 一个入口收口全部备份能力：自动备份是开关，
                            // 立即备份 / 导出 / 恢复是动作，都在弹层里区分。
                            AppListRow(
                              label: '备份与恢复',
                              value: _backupOverviewText(),
                              chevron: true,
                              // 备份失败不能只藏在弹层里：设置首屏给一个红点，
                              // 让「最近一次没备份成功」在打开设置时立刻可见。
                              trailing: _backupFailed
                                  ? Container(
                                      width: 8,
                                      height: 8,
                                      decoration: BoxDecoration(
                                        color: colors.danger,
                                        shape: BoxShape.circle,
                                      ),
                                    )
                                  : null,
                              onTap: _openBackupPage,
                            ),
                            AppListRow(
                              label: '回收站',
                              chevron: true,
                              onTap: _openTrash,
                            ),
                            // 存储只做「看」和「清」：不引入数据库维护、
                            // 不做容量上限，避免和本地文件的直觉冲突。
                            AppListRow(
                              label: '存储空间',
                              value: _storageLabel(),
                              chevron: true,
                              onTap: _openStorage,
                            ),
                            // 「数据与隐私」原来是一行纯说明弹层（零操作），
                            // 内容已并入「关于」页，这里不再占一级入口。
                          ],
                        ),
                        // 兜底卡片：与上面带标题的分组保持同等呼吸。
                        const SizedBox(height: 24),
                        AppListSection(
                          children: <Widget>[
                            AppListRow(
                              label: '关于',
                              value: _appInfo?.displayVersion,
                              chevron: true,
                              onTap: _openAbout,
                            ),
                          ],
                        ),
                        // 底部留白：说明已收进「关于」页，页面不再堆弱文字。
                        const SizedBox(height: 32),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _openAbout() async {
    hideSnack(context);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const AboutPage(),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, AppColors colors) {
    // 与内容同一版心：宽屏下返回键/标题不再贴着窗口左缘。
    return ContentFrame(
      child: SizedBox(
        height: AppSize.navBar,
        child: Row(
          children: <Widget>[
            const AppBackButton(),
            // 标题与箭头同属「返回」热区：点标题也能返回（主流桌面应用惯例）。
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.of(context).maybePop(),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                child: Text(
                  '设置',
                  style: AppText.sheetTitle.copyWith(color: colors.text),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _autoLockLabel(int seconds) {
    switch (seconds) {
      case 60:
        return '1 分钟';
      case 300:
        return '5 分钟';
      default:
        return '立即';
    }
  }

  /// 开关应用锁：开启时优先用系统凭证；设备无安全锁屏则要求设置 PIN。
  Future<void> _toggleAppLock(NoteSettings settings) async {
    if (settings.lockEnabled) {
      final bool ok = await verifyIdentity(
        context,
        repository: repository,
        reason: '验证身份后关闭应用锁',
      );
      if (!ok || !mounted) {
        return;
      }
      // 验证过程中可能写过失败计数（成功后清零），必须取最新设置再改，
      // 否则会把过期的 settings 整份写回去。
      await repository.updateSettings(
        repository.settings.copyWith(lockEnabled: false),
      );
      if (mounted) {
        _showSnack('已关闭应用锁');
      }
      return;
    }

    final bool deviceSecure = await kSecurity.isDeviceSecure();
    String? pinHash = settings.pinHash;
    String? pinSalt = settings.pinSalt;
    if (!deviceSecure && pinHash == null) {
      if (!mounted) {
        return;
      }
      final String? pin = await promptPinSheet(context, title: '设置应用锁 PIN');
      if (pin == null || !mounted) {
        return;
      }
      try {
        pinSalt = await kSecurity.randomSalt();
        pinHash = await kSecurity.hashPin(pin: pin, salt: pinSalt);
      } catch (error) {
        if (mounted) {
          _showSnack('开启失败：$error');
        }
        return;
      }
    }
    await repository.updateSettings(
      settings.copyWith(
        lockEnabled: true,
        pinHash: pinHash,
        pinSalt: pinSalt,
      ),
    );
    if (mounted) {
      _showSnack(
        deviceSecure ? '已开启应用锁：使用系统锁屏验证' : '已开启应用锁：使用 PIN 解锁',
      );
    }
  }

  /// 应用锁的二级入口：开启后把「自动锁定」和「关闭应用锁」收在这里，
  /// 顶层设置页只保留一行，避免安全分组越堆越长。
  Future<void> _openAppLockSettings(NoteSettings settings) async {
    if (!settings.lockEnabled) {
      await _toggleAppLock(settings);
      return;
    }
    final String? action = await showXiaojiActionSheet<String>(
      context: context,
      title: '应用锁',
      actions: <SheetAction<String>>[
        SheetAction<String>(
          value: 'autoLock',
          label: '自动锁定：${_autoLockLabel(settings.autoLockSeconds)}',
          icon: Icons.timer_outlined,
        ),
        const SheetAction<String>(
          value: 'disable',
          label: '关闭应用锁',
          icon: Icons.lock_open_outlined,
          destructive: true,
        ),
      ],
    );
    if (action == null || !mounted) {
      return;
    }
    switch (action) {
      case 'autoLock':
        await _pickAutoLock(settings);
      case 'disable':
        await _toggleAppLock(settings);
    }
  }

  Future<void> _pickAutoLock(NoteSettings settings) async {
    final int? picked = await _pickOption<int>(
      context: context,
      title: '自动锁定',
      options: const <int>[0, 60, 300],
      current: settings.autoLockSeconds,
      labelOf: _autoLockLabel,
    );
    if (picked == null || !mounted) {
      return;
    }
    await repository.updateSettings(settings.copyWith(autoLockSeconds: picked));
  }

  Future<void> _pickTheme(BuildContext context, NoteSettings settings) async {
    final picked = await _pickOption<AppThemeMode>(
      context: context,
      title: '主题',
      options: AppThemeMode.values,
      current: settings.theme,
      labelOf: (AppThemeMode mode) => mode.label,
    );
    if (picked == null) {
      return;
    }
    await repository.updateSettings(settings.copyWith(theme: picked));
  }

  Future<void> _pickDensity(BuildContext context, NoteSettings settings) async {
    final picked = await _pickOption<ListDensity>(
      context: context,
      title: '列表密度',
      options: ListDensity.values,
      current: settings.density,
      labelOf: (ListDensity density) => density.label,
    );
    if (picked == null) {
      return;
    }
    await repository.updateSettings(settings.copyWith(density: picked));
  }

  Future<T?> _pickOption<T>({
    required BuildContext context,
    required String title,
    required List<T> options,
    required T current,
    required String Function(T option) labelOf,
  }) {
    final colors = AppColors.of(context);
    return showXiaojiSheet<T>(
      context: context,
      builder: (BuildContext sheetContext) {
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Padding(
                  // 标题与行内容同一条左缘（16），不再额外缩进。
                  padding: const EdgeInsets.fromLTRB(0, 8, 0, 12),
                  child: Text(
                    title,
                    style: AppText.sheetTitle.copyWith(color: colors.text),
                  ),
                ),
                for (var i = 0; i < options.length; i++) ...<Widget>[
                  if (i > 0)
                    Divider(
                      height: 0.5,
                      thickness: 0.5,
                      indent: AppSpace.lg,
                      color: colors.divider,
                    ),
                  AppPressable(
                    onTap: () => Navigator.of(sheetContext).pop(options[i]),
                    pressedScale: 1,
                    pressedColor: AppPress.overlay(context),
                    child: Container(
                      height: AppSize.actionRow,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      alignment: Alignment.centerLeft,
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              labelOf(options[i]),
                              style: TextStyle(
                                  fontSize: AppFontSize.summary,
                                  color: colors.text),
                            ),
                          ),
                          if (options[i] == current)
                            Icon(Icons.check_rounded,
                                size: AppIcon.chevron, color: colors.accent),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _openTrash() async {
    hideSnack(context);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => TrashPage(repository: repository),
      ),
    );
  }

  Future<void> _pickSortOrder(
    BuildContext context,
    NoteSettings settings,
  ) async {
    final picked = await _pickOption<SortOrder>(
      context: context,
      title: '排序方式',
      options: SortOrder.values,
      current: settings.sortOrder,
      labelOf: (SortOrder order) => order.label,
    );
    if (picked == null) {
      return;
    }
    await repository.updateSettings(settings.copyWith(sortOrder: picked));
  }

  void _showSnack(String text) {
    showSnack(context, message: text);
  }
}


/// 人类可读的字节数：B / KB / MB / GB。
String _formatBytes(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  const List<String> units = <String>['KB', 'MB', 'GB', 'TB'];
  double value = bytes / 1024;
  int index = 0;
  while (value >= 1024 && index < units.length - 1) {
    value /= 1024;
    index += 1;
  }
  final String text =
      value >= 100 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);
  return '$text ${units[index]}';
}
