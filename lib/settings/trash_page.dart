import 'package:flutter/material.dart';

import '../data/note_repository.dart';
import '../data/note_store.dart';
import '../theme/app_theme.dart';
import '../ui/app_icon_button.dart';
import '../ui/app_empty_state.dart';
import '../ui/app_list.dart';
import '../ui/content_frame.dart';
import '../ui/pressable.dart';
import '../ui/action_sheet.dart';
import '../ui/show_sheet.dart';
import '../ui/snack.dart';
import '../util/date_format.dart';

/// 「回收站」：删除后的正文与附件都在这里，可恢复或彻底删除。
///
/// 保留 30 天，超期由启动时的清理任务自动移除；页面底部常驻说明，
/// 用户不用去猜「删了还能不能找回来」。
class TrashPage extends StatefulWidget {
  const TrashPage({super.key, required this.repository});

  final NoteRepository repository;

  @override
  State<TrashPage> createState() => _TrashPageState();
}

class _TrashPageState extends State<TrashPage> {
  List<TrashedNote> _entries = const <TrashedNote>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final entries = await widget.repository.loadTrash();
    if (!mounted) {
      return;
    }
    setState(() {
      _entries = entries;
      _loading = false;
    });
  }

  Future<void> _showActions(TrashedNote entry) async {
    final String? action = await showXiaojiActionSheet<String>(
      context: context,
      title: entry.title.isEmpty ? '这条小记' : entry.title,
      actions: <SheetAction<String>>[
        const SheetAction<String>(
          value: 'restore',
          label: '恢复',
          icon: Icons.restore_rounded,
        ),
        const SheetAction<String>(
          value: 'purge',
          label: '彻底删除',
          icon: Icons.delete_forever_outlined,
          destructive: true,
        ),
      ],
    );
    if (!mounted || action == null) {
      return;
    }
    if (action == 'restore') {
      await _restore(entry);
    } else if (action == 'purge') {
      await _purge(entry);
    }
  }

  Future<void> _restore(TrashedNote entry) async {
    final restored = await widget.repository.restoreFromTrash(entry);
    if (!mounted) {
      return;
    }
    showSnack(
      context,
      message: restored != null
          ? '已恢复这条小记'
          : widget.repository.notes.any((note) => note.id == entry.id)
              ? '笔记已存在，未覆盖。旧稿仍在回收站。'
              : '恢复失败：文件已损坏',
    );
    await _reload();
  }

  Future<void> _purge(TrashedNote entry) async {
    final confirmed = await showXiaojiConfirmSheet(
      context: context,
      title: '彻底删除？',
      message: '正文和附件都会被永久删除，无法恢复。',
      confirmLabel: '彻底删除',
      destructive: true,
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await widget.repository.purgeTrash(entry);
    await _reload();
  }

  Future<void> _clearAll() async {
    final confirmed = await showXiaojiConfirmSheet(
      context: context,
      title: '清空回收站？',
      message: '${_entries.length} 条小记的正文和附件都会被永久删除。',
      confirmLabel: '清空',
      destructive: true,
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await widget.repository.purgeAllTrash();
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);

    return Scaffold(
      backgroundColor: colors.pageAlt,
      body: SafeArea(
        child: Column(
          children: <Widget>[
            _buildHeader(colors),
            Expanded(
              child: _loading
                  // 与主页同一个加载指示：空白首帧容易被误认为「打不开」。
                  ? const Center(
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 1.6),
                      ),
                    )
                  : _entries.isEmpty
                      ? _buildEmpty()
                      : ContentFrame(
                          child: ListView(
                            padding: const EdgeInsets.fromLTRB(
                              AppSpace.page,
                              8,
                              AppSpace.page,
                              24,
                            ),
                            children: <Widget>[
                              AppListSection(
                                footer: '删除的小记会保留 30 天，到期自动清理。',
                                children: <Widget>[
                                  for (final entry in _entries)
                                    _TrashTile(
                                      entry: entry,
                                      onTap: () => _showActions(entry),
                                      onRestore: () => _restore(entry),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(AppColors colors) {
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
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 11),
                child: Text(
                  '回收站',
                  style: AppText.sheetTitle.copyWith(color: colors.text),
                ),
              ),
            ),
            const Spacer(),
            if (_entries.isNotEmpty)
              AppPressable(
                onTap: _clearAll,
                pressedScale: 0.96,
                pressedOpacity: 0.7,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpace.sm,
                    vertical: 10,
                  ),
                  child: Text(
                    '清空',
                    style: TextStyle(
                      fontSize: AppFontSize.labelLg,
                      fontWeight: AppWeight.medium,
                      color: colors.danger,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmpty() {
    return const AppEmptyState(
      icon: Icons.delete_outline_rounded,
      title: '回收站是空的',
      hint: '删除的小记会在这里保留 30 天',
    );
  }
}

class _TrashTile extends StatelessWidget {
  const _TrashTile({
    required this.entry,
    required this.onTap,
    required this.onRestore,
  });

  final TrashedNote entry;
  final VoidCallback onTap;
  final VoidCallback onRestore;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final title = entry.locked
        ? (entry.title.isEmpty ? '已锁定' : entry.title)
        : (entry.title.isEmpty ? '（无内容）' : entry.title);
    final detail = <String>[
      formatListTime(entry.deletedAt),
      if (entry.legacyFile) '附件已丢失' else if (entry.hasAssets) '含附件',
    ].join(' · ');

    return AppPressable(
      onTap: onTap,
      pressedColor: AppPress.overlay(context),
      pressedScale: 1,
      pressedOpacity: 1,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpace.lg,
          12,
          AppSpace.sm,
          12,
        ),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      if (entry.locked) ...<Widget>[
                        Icon(Icons.lock_outline_rounded,
                            size: AppIcon.badge, color: colors.tertiary),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppFontSize.summary,
                            height: 1.3,
                            fontWeight: AppWeight.medium,
                            color:
                                entry.locked ? colors.secondary : colors.text,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppFontSize.caption,
                      height: 1.3,
                      color: colors.tertiary,
                    ),
                  ),
                ],
              ),
            ),
            AppPressable(
              onTap: onRestore,
              pressedScale: 0.96,
              pressedOpacity: 0.7,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 11,
                ),
                child: Text(
                  '恢复',
                  style: TextStyle(
                    fontSize: AppFontSize.value,
                    fontWeight: AppWeight.medium,
                    color: colors.accent,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
