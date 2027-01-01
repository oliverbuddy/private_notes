import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show
        HapticFeedback,
        MethodChannel,
        MissingPluginException,
        PlatformException,
        SystemNavigator;

import '../app/shortcuts.dart';
import '../data/note_repository.dart';
import '../editor/block.dart';
import '../editor/lab/image_display_size.dart';
import '../editor/lab/new_editor_page.dart';
import '../editor/tag_editor_sheet.dart';
import '../security/unlock.dart';
import '../models/note.dart';
import '../models/note_settings.dart';
import '../settings/settings_page.dart';
import '../settings/tags_page.dart';
import '../theme/app_theme.dart';
import '../ui/action_sheet.dart';
import '../ui/app_empty_state.dart';
import '../ui/app_icon_button.dart';
import '../ui/content_frame.dart';
import '../ui/note_actions.dart';
import '../ui/pressable.dart';
import '../ui/show_sheet.dart';
import '../ui/snack.dart';
import '../ui/tag_chip.dart';
import '../util/attachment_limits.dart';
import '../util/share.dart';
import 'note_preview_cache.dart';
import 'note_tile_comfortable.dart';
import 'note_tile_compact.dart';

/// 系统动作通道（与 MainActivity 的 `xiaoji/native` 对应）。
const MethodChannel _nativeChannel = MethodChannel('xiaoji/native');

/// 主页：时间流式的笔记列表。
///
/// 信息层级刻意只有三层：标题栏 / 标签筛选 / 列表。
/// 这类工具一旦出现「今日统计」「使用时长」之类的装饰，就会从「随手记」变成「要维护的东西」。
class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.repository,
    this.startWithNewNote = false,
    this.startWithNewTodo = false,
  });

  final NoteRepository repository;

  /// 由桌面图标长按「新建小记」冷启动时为 true。
  final bool startWithNewNote;

  /// 由桌面图标长按「新建待办」冷启动时为 true。
  final bool startWithNewTodo;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  bool _searchMode = false;

  /// 防止「冷启动 + 回到前台」两次消费到同一份分享内容。
  bool _importingShare = false;

  /// 「新建待办」快捷方式预填的正文：解析后就是一个待办块，
  /// 首帧光标再落到末尾，用户点完直接打字。
  static const String _newTodoBody = '- [ ] ';

  /// 本次会话是否已经提示过备份失败（每个会话最多一次，不落盘）。
  bool _backupFailureNotified = false;

  NoteRepository get _repo => widget.repository;

  /// 页面左右边距：窄屏（<360dp）收一档到 12，给正文多留 8dp；
  /// 主流宽度保持 16。标题栏、搜索栏、列表卡片共用同一值，左缘始终对齐。
  double get _pageInset =>
      MediaQuery.sizeOf(context).width < 360 ? 12 : AppSpace.page;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    newNoteRequests.addListener(_onShortcutNewNote);
    newTodoRequests.addListener(_onShortcutNewTodo);
    if (widget.startWithNewNote) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openEditor(null));
    } else if (widget.startWithNewTodo) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _openEditor(null, initialBody: _newTodoBody),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _consumeShared());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 应用在后台时从别的 App 分享进来，系统会走 onNewIntent，
    // 原生存下内容；回到前台时再取一次。
    if (state == AppLifecycleState.resumed) {
      _consumeShared();
    }
  }

  /// 冷启动 / 回到前台时把外部内容落成一条笔记。
  ///
  /// 两个来源：
  ///  - 「用其他应用打开」的 `.md` 文件（微信 / 文件管理器）：正文原样导入；
  ///  - 系统分享进来的文本 / 单张图片。
  Future<void> _consumeShared() async {
    if (_importingShare) {
      return;
    }
    _importingShare = true;
    try {
      final OpenedMarkdown? opened = await consumeOpenedMarkdown();
      if (opened != null) {
        if (!mounted) {
          return;
        }
        final DateTime now = DateTime.now();
        final Note note = Note(
          id: Note.generateId(now),
          created: now,
          updated: now,
          body: opened.text,
        );
        await _repo.upsert(note);
        if (!mounted) {
          return;
        }
        await _openEditor(note);
        if (mounted) {
          showSnack(context, message: '已导入 ${opened.name}');
        }
        return;
      }
      // 其他 App「用其他应用打开 / 分享到小记」的文件：一律落成一条新小记
      // 并直接打开详情，方便边看边记 —— 图片内联，其余（含 PDF）作附件卡片。
      final OpenedFile? openedFile = await consumeOpenedFile();
      if (openedFile != null) {
        if (!mounted) {
          return;
        }
        if (openedFile.error != null) {
          showSnack(context, message: _importErrorMessage(openedFile));
          return;
        }
        await _importOpenedFile(openedFile);
        return;
      }
      final SharedContent? content = await consumeSharedContent();
      if (content == null || !mounted) {
        return;
      }
      final DateTime now = DateTime.now();
      final String id = Note.generateId(now);
      final String body = await _sharedBody(id, content);
      final Note note = Note(id: id, created: now, updated: now, body: body);
      await _repo.upsert(note);
      if (!mounted) {
        return;
      }
      await _openEditor(note);
      if (mounted) {
        showSnack(
          context,
          message: content.skipped > 0
              ? '已从其他 App 导入，${content.skipped} 个文件读取失败已跳过'
              : '已从其他 App 导入',
        );
      }
    } catch (error) {
      if (mounted) {
        showSnack(context, message: '导入失败：$error');
      }
    } finally {
      _importingShare = false;
    }
  }

  /// 把一次分享的内容拼成正文：先文案，再按用户选择的顺序排列图片与附件。
  ///
  /// 支持一次分享多张图片 / 多个文件（ACTION_SEND_MULTIPLE）；图片沿用
  /// 小图规则内联，其余文件写成附件卡片。
  Future<String> _sharedBody(String noteId, SharedContent content) async {
    final List<String> blocks = <String>[];
    final String text = (content.text ?? '').trim();
    if (text.isNotEmpty) {
      blocks.add(text);
    }
    for (final SharedItem item in content.items) {
      final String relative = await _repo.store.importAttachment(
        noteId: noteId,
        sourcePath: item.path,
      );
      if (item.kind == SharedItemKind.image) {
        // 与「打开方式」导入、编辑器内插图保持同一条规则：默认小图。
        final String image = imageUrlWithSize(relative, ImageDisplaySize.small);
        blocks.add('![]($image)');
      } else {
        blocks.add('[${_attachmentLabel(item.name)}]($relative)');
      }
    }
    return blocks.join('\n\n');
  }

  /// 把外部文件导入成一条新小记：图片内联，其余写进附件卡片。
  ///
  /// 附件卡片用 `[原文件名](assets/…)`：详情页会渲染成文件卡片，点开时
  /// PDF / 文本走应用内预览，其余交给系统查看器（见新编辑页的附件处理）。
  /// 文件名只作为展示文本，去掉会破坏 markdown 链接结构的方括号与换行。
  Future<void> _importOpenedFile(OpenedFile file) async {
    final DateTime now = DateTime.now();
    final String id = Note.generateId(now);
    final String relative = await _repo.store.importAttachment(
      noteId: id,
      sourcePath: file.path,
    );
    // 图片按现有规则默认小图（与编辑器内插入图片一致）：新导入的图片
    // 不该一上来就占满整屏，需要看细节时长按图片切「大图」。
    final String body = file.isImage
        ? '![](${imageUrlWithSize(relative, ImageDisplaySize.small)})'
        : '[${_attachmentLabel(file.name)}]($relative)';
    final Note note = Note(id: id, created: now, updated: now, body: body);
    await _repo.upsert(note);
    if (!mounted) {
      return;
    }
    await _openEditor(note);
    if (mounted) {
      showSnack(
        context,
        message: file.isImage ? '已导入图片到新小记' : '已作为附件保存到新小记',
      );
    }
  }

  /// 附件卡片的展示名：去掉 markdown 链接里的保留字符与换行。
  String _attachmentLabel(String name) {
    final String cleaned = name.replaceAll(RegExp(r'[\[\]\r\n]'), ' ').trim();
    return cleaned.isEmpty ? '附件' : cleaned;
  }

  /// 原生侧导入失败时的提示文案。
  String _importErrorMessage(OpenedFile file) {
    switch (file.error) {
      case 'too_large':
        final int? limit = file.limitBytes;
        return '「${file.name}」超过 '
            '${limit == null ? '200 MB' : attachmentLimitLabel(limit)}，未导入';
      case 'copy_failed':
        return '「${file.name}」读取失败，未导入';
      default:
        return '「${file.name}」导入失败';
    }
  }

  void _onShortcutNewNote() {
    if (!mounted) {
      return;
    }
    _openEditor(null);
  }

  void _onShortcutNewTodo() {
    if (!mounted) {
      return;
    }
    _openEditor(null, initialBody: _newTodoBody);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    newNoteRequests.removeListener(_onShortcutNewNote);
    newTodoRequests.removeListener(_onShortcutNewTodo);
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _enterSearch() {
    setState(() {
      _searchMode = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _searchFocus.requestFocus();
    });
  }

  void _exitSearch() {
    _searchController.clear();
    _repo.setQuery('');
    _searchFocus.unfocus();
    setState(() {
      _searchMode = false;
    });
  }

  /// 主页返回：只把任务退到后台，不结束进程。
  ///
  /// 交给系统默认处理会 finish Activity、销毁 Flutter 引擎，用户下次点图标
  /// 就是冷启动（列表重建、滚动位置与搜索状态全丢）。主流 App 的做法是
  /// 退到桌面但保留页面状态，这里走原生的 `moveTaskToBack`。
  Future<void> _moveTaskToBack() async {
    try {
      final bool moved =
          await _nativeChannel.invokeMethod<bool>('moveTaskToBack') ?? false;
      if (moved) {
        return;
      }
    } on MissingPluginException {
      // 桌面 / 测试环境没有原生实现：退回系统默认返回。
    } on PlatformException {
      // 原生侧失败时同样不把用户卡在页面里。
    }
    await SystemNavigator.pop();
  }

  Future<void> _openEditor(
    Note? note, {
    bool shareOnOpen = false,
    String? initialBody,
  }) async {
    // 内核迁移收尾：全量切换到新内核编辑页（点卡片/新建/桌面快捷方式
    // 都汇聚在这里）。新建时先造好笔记对象，没有任何编辑就不会落盘，
    // 不会堆出空白笔记。
    Note? unlocked = note;
    if (note != null && note.locked) {
      // 锁定笔记：每次打开都要验证身份，解密后的正文只留在当前页面内存。
      final bool ok = await verifyIdentity(
        context,
        repository: _repo,
        reason: '解锁这条笔记',
      );
      if (!ok || !mounted) {
        return;
      }
      try {
        unlocked = note.copyWith(body: await _repo.store.readNoteBody(note));
      } catch (error) {
        if (mounted) {
          showSnack(context, message: '解锁失败：$error');
        }
        return;
      }
    }
    if (!mounted) {
      return;
    }
    // 离开列表页时收起提示条，避免「已移到回收站」跟着进入编辑页。
    hideSnack(context);
    final effective = unlocked ??
        Note(
          id: Note.generateId(DateTime.now()),
          created: DateTime.now(),
          updated: DateTime.now(),
          // 新建待办会预填一个空待办块；普通新建保持空白，不落空笔记。
          body: initialBody ?? '',
        );
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => NewEditorPage(
          repository: _repo,
          note: effective,
          // 新建时自动聚焦并拉起输入法；点开已有小记保持浏览态。
          autoFocus: note == null,
          shareOnOpen: shareOnOpen,
        ),
      ),
    );
  }

  Future<void> _openSettings() async {
    hideSnack(context);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => SettingsPage(repository: _repo),
      ),
    );
    _syncSearchStateAfterReturn();
  }

  /// 设置页里恢复备份会清空仓库的筛选与搜索词，主页的搜索框与搜索模式
  /// 也要同步退出，否则会停在「框里有字、列表却是全部」的错位状态。
  void _syncSearchStateAfterReturn() {
    if (!mounted) {
      return;
    }
    if (_repo.query.isEmpty &&
        _repo.activeTag == null &&
        _searchController.text.isNotEmpty) {
      _searchController.clear();
      setState(() => _searchMode = false);
    }
  }

  Future<void> _showNoteActions(Note note, {bool haptic = true}) async {
    // 长按是「重」手势，给一次轻震反馈，用户能确认按到了（与系统列表一致）。
    // 点卡片上的「⋯」是普通点击，不震。
    if (haptic) {
      HapticFeedback.mediumImpact();
    }
    // 首页只放快速整理与转发动作；内容操作在详情页完成。
    final String firstLine =
        note.locked ? '' : plainSummary(note.body).split('\n').first.trim();
    // 锁定笔记用明文标题，找到目标后不必先解锁才知道是哪条。
    final String menuTitle = note.locked
        ? (note.title.isEmpty ? '已锁定' : note.title)
        : (firstLine.isEmpty ? '（无正文）' : firstLine);
    final action = await showXiaojiActionSheet<String>(
      context: context,
      title: menuTitle,
      actions: buildNoteActions(note),
    );
    if (action == null || !mounted) {
      return;
    }
    switch (action) {
      case 'pin':
        await _repo.togglePin(note);
      case 'tags':
        await _editNoteTags(note);
      case 'shareImage':
        // 分享图依赖详情页的真实渲染结果，先打开详情再自动触发分享。
        await _openEditor(note, shareOnOpen: true);
      case 'lock':
        if (note.locked) {
          await _unlockNote(note);
        } else {
          await _lockNote(note);
        }
      case 'delete':
        await _confirmDelete(note);
    }
  }

  /// 从列表直接改标签：与详情页「编辑标签」同一套解析与落盘逻辑。
  Future<void> _editNoteTags(Note note) async {
    final String? result = await showTagEditorSheet(
      context: context,
      initialText: note.tags.join(', '),
      candidates: _repo.tags,
    );
    if (result == null || !mounted) {
      return;
    }
    // 改标签属于元信息调整，不刷新 updated：与详情页「编辑标签」保持一致，
    // 避免只改标签就跳到「最近更新」最前。
    await _repo.upsert(note.copyWith(tags: Note.parseTags(result)));
  }

  /// 从列表直接锁定：与编辑页「锁定」同一套语义（正文加密，附件不加密）。
  ///
  /// 同时把正文首行留成明文标题：列表只显示标题与标签，正文和缩略图
  /// 都不出现，既保留私密性，又不用逐个解锁才能认出是哪条。
  Future<void> _lockNote(Note note) async {
    final bool? confirmed = await showXiaojiConfirmSheet(
      context: context,
      title: '锁定这条笔记？',
      message: '锁定后正文加密保存，每次打开都要验证身份。'
          '首行会作为标题保留在列表里，方便查找；图片和附件不加密。',
      confirmLabel: '锁定',
    );
    if (confirmed != true || !mounted) {
      return;
    }
    // 没有系统锁屏、也没有备用 PIN 时先设一个，否则锁定后无从验证。
    if (!await _ensureVerificationAvailable()) {
      return;
    }
    try {
      await _repo.upsert(note.copyWith(
        locked: true,
        title: Note.deriveLockedTitle(note.body),
        updated: DateTime.now(),
      ));
      if (mounted) {
        showSnack(context, message: '已锁定，正文已加密保存');
      }
    } catch (error) {
      if (mounted) {
        showSnack(context, message: '锁定失败：$error');
      }
    }
  }

  /// 取消锁定：先验证身份，再把解密后的正文明文写回。
  Future<void> _unlockNote(Note note) async {
    final bool ok = await verifyIdentity(
      context,
      repository: _repo,
      reason: '取消锁定这条笔记',
    );
    if (!ok || !mounted) {
      return;
    }
    try {
      final String plain = await _repo.store.readNoteBody(note);
      await _repo.upsert(
        // 正文已明文落盘，明文标题不再需要，清掉避免残留副本。
        note.copyWith(
          body: plain,
          locked: false,
          title: '',
          updated: DateTime.now(),
        ),
      );
      if (mounted) {
        showSnack(context, message: '已取消锁定');
      }
    } catch (error) {
      if (mounted) {
        showSnack(context, message: '取消锁定失败：$error');
      }
    }
  }

  /// 确保至少有一种可用的身份验证方式（系统凭证或应用 PIN）。
  Future<bool> _ensureVerificationAvailable() async {
    final NoteSettings settings = _repo.settings;
    try {
      if (await kSecurity.isDeviceSecure() || settings.pinHash != null) {
        return true;
      }
      if (!mounted) {
        return false;
      }
      final String? pin = await promptPinSheet(context, title: '设置解锁 PIN');
      if (pin == null || !mounted) {
        return false;
      }
      final String salt = await kSecurity.randomSalt();
      final String hash = await kSecurity.hashPin(pin: pin, salt: salt);
      await _repo.updateSettings(
        settings.copyWith(pinHash: hash, pinSalt: salt),
      );
      return true;
    } catch (error) {
      if (mounted) {
        showSnack(context, message: '无法启用锁定：$error');
      }
      return false;
    }
  }

  /// 标题栏标签按钮 → 「按标签筛选」弹层。
  ///
  /// 点选即生效并收起弹层：筛选是个轻动作，不值得再多按一次「确定」。
  /// 标签的改名 / 合并 / 删除收在这层右上角的「管理」里 —— 在哪里用就在
  /// 哪里管，不必再绕到设置页。
  Future<void> _showTagFilterSheet() async {
    final bool? manage = await showXiaojiSheet<bool>(
      context: context,
      builder: (BuildContext sheetContext) {
        final colors = AppColors.of(sheetContext);
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpace.page,
              AppSpace.xs,
              AppSpace.page,
              AppSpace.lg,
            ),
            child: ListenableBuilder(
              listenable: _repo,
              builder: (BuildContext context, Widget? _) {
                final tags = _repo.tags;
                final active = _repo.activeTag;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            '按标签筛选',
                            style:
                                AppText.sheetTitle.copyWith(color: colors.text),
                          ),
                        ),
                        if (tags.isNotEmpty)
                          // 弹层里的文字动作也走全站蒙层按压，不再混入
                          // TextButton 的 Material 水波纹。
                          AppPressable(
                            onTap: () =>
                                Navigator.of(sheetContext).pop(true),
                            pressedScale: 0.98,
                            pressedOpacity: 0.7,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 6,
                              ),
                              child: Text(
                                '管理',
                                style: TextStyle(
                                  fontSize: AppFontSize.label,
                                  fontWeight: AppWeight.medium,
                                  color: colors.accent,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: AppSpace.md),
                    Wrap(
                      spacing: AppSpace.sm,
                      runSpacing: AppSpace.sm,
                      children: <Widget>[
                        _AllFilterChip(
                          selected: active == null,
                          onTap: () {
                            _repo.setActiveTag(null);
                            Navigator.of(sheetContext).pop();
                          },
                        ),
                        for (final tag in tags)
                          // 与标签弹层共用同一枚候选胶囊：32 高连续圆角 +
                          // 色点 / ×，点已选项取消筛选。
                          TagCandidateChip(
                            label: tag,
                            selected: active == tag,
                            onTap: () {
                              _repo.setActiveTag(active == tag ? null : tag);
                              Navigator.of(sheetContext).pop();
                            },
                          ),
                      ],
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
    if (manage != true || !mounted) {
      return;
    }
    hideSnack(context);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => TagsPage(repository: _repo),
      ),
    );
  }

  Future<void> _confirmDelete(Note note) async {
    final confirmed = await showXiaojiConfirmSheet(
      context: context,
      title: '删除这条小记？',
      message: '正文和附件会一起移到「回收站」，30 天后自动清理。',
      confirmLabel: '删除',
      destructive: true,
    );
    if (confirmed != true || !mounted) {
      return;
    }
    // 锁定笔记删除前必须验证身份：旁人拿到解锁中的手机，不能直接把
    // 锁定内容丢进回收站（虽然可恢复，但也是一次擦除行为）。
    if (note.locked) {
      final bool ok = await verifyIdentity(
        context,
        repository: _repo,
        reason: '删除这条锁定笔记',
      );
      if (!ok || !mounted) {
        return;
      }
    }
    await _repo.remove(note);
    if (!mounted) {
      return;
    }
    // 删除不再「不可逆」：正文和附件整体进了回收站，这里给一次即时撤销。
    showSnack(
      context,
      message: '已移到「回收站」',
      action: SnackBarAction(
        label: '撤销',
        onPressed: () async {
          final restored = await _repo.undoDelete(note.id);
          if (!restored && mounted) {
            showSnack(context, message: '未撤销，现有笔记未改动，请查看回收站');
          }
        },
      ),
    );
  }

  /// 备份失败在首页提醒一次（会话内去重）。
  ///
  /// 自动备份失败原先只在设置页可见，用户不主动点进去就永远不知道
  /// 「最近没备份上」。这里用 SnackBar 轻量提示，不打断首页布局；
  /// 只提示一次，避免每次 rebuild 都弹。
  void _maybeNotifyBackupFailure(bool hasNotes) {
    if (_backupFailureNotified || !hasNotes) {
      return;
    }
    if (_repo.lastBackupError == null &&
        _repo.lastExternalBackupError == null) {
      return;
    }
    _backupFailureNotified = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      showSnack(
        context,
        message: '自动备份失败，可在「设置 › 备份与恢复」里重试',
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final density = _repo.settings.density;
    // 舒适档统一「卡片比底色亮一档」：浅色灰底白卡、深色黑底 #1A1A1A 卡。
    // 之前深色下底色误用了 page（和卡片同色），卡片轮廓会完全消失；
    // 现在固定用 pageAlt 当底色，与设置页同一套层次。
    final comfortableBg = colors.pageAlt;
    // 平板/横屏：悬浮球跟着内容版心收进来，不再贴着屏幕最右缘
    // （正文与标题都居中收窄了，只有 FAB 贴边会显得整页错位）。
    final double screenWidth = MediaQuery.sizeOf(context).width;
    final double contentWidth = AppBreakpoints.contentMaxWidth(screenWidth);
    final double fabEndInset = math.max(0, (screenWidth - contentWidth) / 2);

    // 根路由拦截系统返回（侧滑手势 / 返回键）：
    // 搜索态先退出搜索，否则退到后台而不是销毁进程，体验与主流 App 一致。
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, void result) {
        if (didPop) {
          return;
        }
        if (_searchMode) {
          _exitSearch();
          return;
        }
        _moveTaskToBack();
      },
      child: Scaffold(
        // 两档密度两种底色语义：紧凑 = 纯色列表（文字对比优先），
        // 舒适 = 卡片浮在次级底色上。
        backgroundColor:
            density == ListDensity.compact ? colors.page : comfortableBg,
        body: SafeArea(
          bottom: false,
          child: ListenableBuilder(
            listenable: _repo,
            builder: (BuildContext context, Widget? child) {
              final notes = _repo.visibleNotes;
              _maybeNotifyBackupFailure(notes.isNotEmpty);
              return Column(
                children: <Widget>[
                  // 顶栏与列表用同一条内容宽度：宽屏下列表被 ContentFrame
                  // 收窄居中，标题/搜索框若还贴着屏幕边，两者会左右错位。
                  ContentFrame(
                    child: _searchMode
                        ? _buildSearchBar(colors)
                        : _buildTitleBar(colors),
                  ),
                  if (_repo.isSearching && !_repo.isLoading)
                    ContentFrame(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          _pageInset,
                          AppSpace.xs,
                          _pageInset,
                          AppSpace.sm,
                        ),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            '共 ${notes.length} 条',
                            style: TextStyle(
                              fontSize: AppFontSize.caption,
                              letterSpacing: 0.2,
                              color: colors.tertiary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  Expanded(
                    child: _repo.isLoading
                        ? const Center(
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child:
                                  CircularProgressIndicator(strokeWidth: 1.6),
                            ),
                          )
                        : (notes.isEmpty
                            ? _EmptyState(searching: _repo.isSearching)
                            // 平板：内容限宽居中，长列表不拉满整屏。
                            : ContentFrame(
                                child: _buildList(colors, notes, density),
                              )),
                  ),
                ],
              );
            },
          ),
        ),
        // 右下角悬浮球：与 Keep / 备忘录一致，只有一个新建入口，
        // 不占用列表高度；搜索态隐藏，避免和键盘抢位置。
        floatingActionButton: _searchMode
            ? null
            // 蓝色浮动按钮：与全站卡片/按钮同用连续圆角，按下缩到 95%。
            : Padding(
                padding: EdgeInsets.only(right: fabEndInset),
                child: Tooltip(
                  message: '新建小记',
                  child: AppPressable(
                    onTap: () => _openEditor(null),
                    pressedScale: 0.95,
                    pressedOpacity: 0.9,
                    child: Container(
                      width: 56,
                      height: 56,
                      decoration: ShapeDecoration(
                        color: colors.fabBackground,
                        shape: AppShape.continuous(AppRadius.fab),
                        shadows: AppShadow.floating,
                      ),
                      child: Icon(
                        // 实色圆底上用实心笔（与 Gmail 新建按钮同一处理）：
                        // 描边笔在饱和蓝上笔画偏细，远看容易糊成一团。
                        Icons.edit_rounded,
                        size: AppIcon.fab,
                        color: colors.fabForeground,
                      ),
                    ),
                  ),
                ),
              ),
        floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      ),
    );
  }

  Widget _buildTitleBar(AppColors colors) {
    final activeTag = _repo.activeTag;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 标题固定两字，先按实际字号（含系统字体缩放）留出宽度，剩下的
        // 才分给标签胶囊和两个 44dp 动作按钮。以前胶囊文字写死 96 上限，
        // 320dp 窄屏 + 系统大字号时整行会溢出约 10dp（顶栏右侧被裁掉，
        // 也就是「有些手机上不好看」的来源），这里改成按可用宽度收缩。
        final double titleWidth =
            MediaQuery.textScalerOf(context).scale(AppFontSize.pageTitle) * 2 +
                12;
        final double rowWidth = constraints.maxWidth - _pageInset - 8;
        final double pillMaxWidth =
            (rowWidth - titleWidth - 44 * 2).clamp(72.0, 220.0);
        return Padding(
          // 上下各 6：与 44dp 图标热区合成 56 的标准导航栏高度。
          // （原 9+44+9=62 比搜索栏高 14，切换搜索态时列表会跳一下。）
          padding: EdgeInsets.fromLTRB(_pageInset, 6, 8, 6),
          child: Row(
            children: <Widget>[
              Text(
                '小记',
                maxLines: 1,
                style: AppText.pageTitle.copyWith(color: colors.text),
              ),
              const Spacer(),
              // 标签入口（语雀式）：未选中时是描边图标；选中后整个入口变成
              // 「图标 + 标签名 + 清除」的胶囊，原位替换图标 —— 筛选状态
              // 一眼可见，也不再用一整行筛选条占掉列表高度。
              if (activeTag == null)
                _IconAction(
                  icon: Icons.sell_outlined,
                  tooltip: '按标签筛选',
                  onTap: _showTagFilterSheet,
                )
              else
                _buildTagPill(colors, activeTag, maxWidth: pillMaxWidth),
              _IconAction(
                icon: Icons.search_rounded,
                tooltip: '搜索',
                onTap: _enterSearch,
              ),
              _IconAction(
                icon: Icons.settings_outlined,
                tooltip: '设置',
                onTap: _openSettings,
              ),
            ],
          ),
        );
      },
    );
  }

  /// 标题栏里的激活标签胶囊：点主体重新打开筛选弹层（可换标签或选
  /// 「全部」清除），点 × 直接清除筛选。
  ///
  /// [maxWidth] 由标题栏按剩余空间算出来：窄屏上标签名截断，胶囊和
  /// 右侧图标都不会被挤出屏幕。
  Widget _buildTagPill(
    AppColors colors,
    String tag, {
    required double maxWidth,
  }) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: AppPressable(
        onTap: _showTagFilterSheet,
        pressedColor: AppPress.overlay(context),
        pressedScale: 0.98,
        pressedOpacity: 1,
        child: Container(
          height: 28,
          padding: const EdgeInsets.only(left: 10),
          decoration: ShapeDecoration(
            color: colors.accentBg,
            shape: AppShape.outlined(
              AppRadius.block,
              colors.chipBorderSelected,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.sell_rounded,
                  size: AppIcon.chip, color: colors.accent),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  '#$tag',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppFontSize.label,
                    height: 1,
                    letterSpacing: 0.1,
                    fontWeight: AppWeight.medium,
                    color: colors.accent,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              // × 独立命中区（热区放大到整格）：清除是个高频轻动作，
              // 不该强迫用户再进弹层绕一圈。
              AppPressable(
                onTap: () => _repo.setActiveTag(null),
                pressedScale: 0.9,
                pressedOpacity: 0.6,
                child: SizedBox(
                  width: 20,
                  height: 28,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Icon(Icons.close_rounded,
                        size: AppIcon.chip, color: colors.accent),
                  ),
                ),
              ),
              const SizedBox(width: 6),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSearchBar(AppColors colors) {
    return Padding(
      // 上下各 8：搜索框 40 + 16 = 56，与标题栏同高，切换搜索态时
      // 列表不会上下跳。
      padding: EdgeInsets.fromLTRB(_pageInset, 8, 10, 8),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Container(
              height: AppSize.button,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: ShapeDecoration(
                // 鸿蒙搜索框：白面（深色为 #1A1A1A）+ 描边。
                // 之前用 surface2，浅色下和页面底色同为浅灰，整个框「消失」了。
                color: colors.page,
                shape: AppShape.outlined(
                  AppRadius.search,
                  colors.chipBorder,
                ),
              ),
              child: Row(
                children: <Widget>[
                  // 搜索框是 40 高的行内容器，放大镜用 20 正好；24 会顶满
                  // 上下留白，看起来比输入文字还重。
                  Icon(Icons.search_rounded,
                      size: AppIcon.compact, color: colors.tertiary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: TextField(
                      controller: _searchController,
                      focusNode: _searchFocus,
                      onChanged: _repo.setQuery,
                      style: TextStyle(
                          fontSize: AppFontSize.body, color: colors.text),
                      cursorColor: colors.accent,
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding: EdgeInsets.zero,
                        border: InputBorder.none,
                        hintText: '搜索',
                        hintStyle: TextStyle(
                            fontSize: AppFontSize.body, color: colors.tertiary),
                      ),
                    ),
                  ),
                  if (_searchController.text.isNotEmpty)
                    AppPressable(
                      onTap: () {
                        _searchController.clear();
                        _repo.setQuery('');
                        setState(() {});
                      },
                      pressedScale: 0.92,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 12,
                        ),
                        child: Icon(Icons.close_rounded,
                            size: AppIcon.chevron, color: colors.tertiary),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          AppPressable(
            onTap: _exitSearch,
            pressedScale: 0.98,
            pressedOpacity: 0.7,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
              child: Text(
                '取消',
                style: TextStyle(
                    fontSize: AppFontSize.labelLg, color: colors.accent),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 一次性「数据只存在本机」提示。
  ///
  /// 不常驻、不弹窗：只在该用户已经写下内容、且从未开过外置备份时出现一次；
  /// 关闭或点「去备份」后写入 settings，永不再现。
  Widget _buildBackupTip(AppColors colors, ListDensity density) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        _pageInset,
        density == ListDensity.compact ? 10 : 2,
        _pageInset,
        12,
      ),
      child: Material(
        color: colors.page,
        shape: AppShape.continuous(AppRadius.card),
        clipBehavior: Clip.antiAlias,
        child: Container(
          decoration: ShapeDecoration(
            shape: AppShape.outlined(AppRadius.card, colors.hairline),
          ),
          padding: const EdgeInsets.fromLTRB(14, 8, 6, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  // 盾牌放进淡色徽章：图标不再是一根细线飘在白卡上，
                  // 与「设置里的分组卡片 / 空态徽章」共用同一套层次。
                  Container(
                    width: 28,
                    height: 28,
                    decoration: ShapeDecoration(
                      color: colors.accentBg,
                      shape: AppShape.continuous(AppRadius.block),
                    ),
                    child: Icon(Icons.shield_outlined,
                        size: AppIcon.inline, color: colors.accent),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '数据只存在这台手机',
                      style: TextStyle(
                        fontSize: AppFontSize.labelLg,
                        height: 1.4,
                        fontWeight: AppWeight.medium,
                        color: colors.text,
                      ),
                    ),
                  ),
                  AppPressable(
                    onTap: _dismissBackupTip,
                    pressedScale: 0.92,
                    child: SizedBox(
                      width: 40,
                      height: 40,
                      child: Icon(Icons.close_rounded,
                          size: AppIcon.inline, color: colors.tertiary),
                    ),
                  ),
                ],
              ),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '卸载会一起删除，建议先开启备份',
                      style: TextStyle(
                        fontSize: AppFontSize.caption,
                        height: 1.4,
                        color: colors.secondary,
                      ),
                    ),
                  ),
                  AppPressable(
                    onTap: _openBackupFromTip,
                    pressedScale: 0.98,
                    pressedOpacity: 0.7,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 10,
                      ),
                      child: Text(
                        '去备份',
                        style: TextStyle(
                          fontSize: AppFontSize.labelLg,
                          fontWeight: AppWeight.medium,
                          color: colors.accent,
                        ),
                      ),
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

  Future<void> _dismissBackupTip() async {
    if (_repo.settings.backupTipShown) {
      return;
    }
    await _repo.updateSettings(
      _repo.settings.copyWith(backupTipShown: true),
    );
  }

  Future<void> _openBackupFromTip() async {
    await _dismissBackupTip();
    if (!mounted) {
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => SettingsPage(
          repository: _repo,
          openBackupOnStart: true,
        ),
      ),
    );
    _syncSearchStateAfterReturn();
  }

  Widget _buildList(AppColors colors, List<Note> notes, ListDensity density) {
    // 紧凑档铺在 page 底上，分隔线用 dividerStrong 才压得住；
    // 舒适档卡片之间的间隙不需要分隔线，保留淡档。
    final separator = density == ListDensity.compact
        ? colors.dividerStrong
        : colors.separator;
    final query = _repo.query;
    // 数据安全提示：只在有内容、没开外置备份、且从未提醒过时出现一次。
    final bool showTip = !_repo.isSearching &&
        notes.isNotEmpty &&
        !_repo.settings.backupTipShown &&
        _repo.settings.externalBackupUri == null;
    final int tipCount = showTip ? 1 : 0;

    return ListView.builder(
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      // 底部留 88dp：56dp 悬浮球 + 上下呼吸，保证最后一条不被遮住。
      padding: EdgeInsets.only(
        top: density == ListDensity.compact ? 4 : 8,
        bottom: 88,
      ),
      itemCount: notes.length + 1 + tipCount,
      itemBuilder: (BuildContext context, int index) {
        if (showTip && index == 0) {
          return _buildBackupTip(colors, density);
        }
        final int noteIndex = index - tipCount;
        // 最后一项是「到底了」提示行，不是笔记。
        // 笔记为空时走的是上面的 _EmptyState，不会进到这里。
        if (noteIndex == notes.length) {
          return Padding(
            padding: const EdgeInsets.only(top: 28, bottom: 24),
            child: Center(
              child: Text(
                '· 到底了 ·',
                style: AppText.caption.copyWith(color: colors.tertiary),
              ),
            ),
          );
        }
        final note = notes[noteIndex];
        // 锁定笔记：正文不在内存里，也不展示缩略图（附件未加密，
        // 但列表里露出图片等于绕过正文锁定）。
        // 正文解析走缓存：图片与附件标记共用同一次 parseBlocks，
        // 不再在每次列表 build 时各解析一遍。
        final NotePreviewData preview =
            note.locked ? NotePreviewData.empty() : notePreviewCache.of(note);
        final List<ImageBlock> images = preview.images;
        // URL 末尾可能带「小图」标记（`#xiaoji-small`）：缩略图必须按
        // 去标记后的真实文件路径取图，否则 Image.file 找不到文件，
        // 列表里只剩一个「破图」图标（详情页正常、首页全坏）。
        // 越界路径（导入的第三方 Markdown 里的 `../`）直接跳过，不读盘。
        final paths = images
            .take(3)
            .map((block) =>
                _repo.store.resolveAssetPath(imageFilePath(block.path)))
            .whereType<String>()
            .toList(growable: false);

        Widget tile;
        if (density == ListDensity.compact) {
          tile = NoteTileCompact(
            note: note,
            query: query,
            // 与标题、舒适档卡片共用同一条左缘（窄屏收一档）。
            horizontalPadding: _pageInset,
            // 紧凑档同样带图：右侧 40dp 小图 + 计数，有附件时退回回形针。
            thumbnailPaths: paths,
            imageCount: images.length,
            hasAttachment: !note.locked && preview.hasAttachment,
            onTap: () => _openEditor(note),
            onLongPress: () => _showNoteActions(note),
            // 可见的「⋯」与长按打开同一张动作菜单；按钮点击不需要震动反馈。
            onMore: () => _showNoteActions(note, haptic: false),
          );
        } else {
          tile = NoteTileComfortable(
            note: note,
            query: query,
            // 纯文字给 5 行；有图时压到 3 行，把高度让给缩略图行，
            // 避免「5 行字 + 一排图」把一张卡撑得半屏高。
            maxSummaryLines: _repo.isSearching ? 2 : (paths.isEmpty ? 5 : 3),
            thumbnailPaths: paths,
            hiddenThumbnailCount: images.length > 3 ? images.length - 3 : 0,
            onTap: () => _openEditor(note),
            onLongPress: () => _showNoteActions(note),
            // 可见的「⋯」与长按打开同一张动作菜单；按钮点击不需要震动反馈。
            onMore: () => _showNoteActions(note, haptic: false),
          );
        }

        // 舒适档卡片化：白卡浮在微灰底上（与设置页同语言），卡与卡留 10 间距。
        // 紧凑档保持通栏分隔线列表 —— 「密度」档位的语义就是更高信息密度。
        if (density == ListDensity.compact) {
          return Column(
            children: <Widget>[
              tile,
              if (noteIndex != notes.length - 1)
                Padding(
                  // 分隔线左右都收进页边距：与文字左缘对齐、右侧不顶到
                  // 屏幕边，紧凑档的「纯底单行」才像一份整齐的清单。
                  padding: EdgeInsets.symmetric(horizontal: _pageInset),
                  child: Container(height: 0.5, color: separator),
                ),
            ],
          );
        }
        return Padding(
          padding: EdgeInsets.symmetric(horizontal: _pageInset),
          child: Column(
            children: <Widget>[
              tile,
              // 卡片间距 12：比 10 更有呼吸感，长列表滚动时卡片边界更清楚。
              // 窄屏收紧到 10，一屏能多露出一点下一条。
              SizedBox(height: _pageInset < AppSpace.page ? 10 : AppSpace.md),
            ],
          ),
        );
      },
    );
  }
}

class _IconAction extends StatelessWidget {
  const _IconAction({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // 44dp 热区（鸿蒙最小可点 40）：三个入口并排也不挤。
    return AppIconButton(
      icon: icon,
      onTap: onTap,
      hitSize: 44,
      tooltip: tooltip,
    );
  }
}

/// 标签筛选弹层里的「全部」选项：不是真实标签，没有色相与 ×，
/// 但几何尺寸、连续圆角描边与按压反馈和 [TagCandidateChip] 保持同一套。
class _AllFilterChip extends StatelessWidget {
  const _AllFilterChip({
    required this.selected,
    required this.onTap,
  });

  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final AppColors colors = AppColors.of(context);
    return AppPressable(
      onTap: onTap,
      pressedColor: AppPress.overlay(context),
      pressedScale: 0.98,
      pressedOpacity: 1,
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: ShapeDecoration(
          color: selected ? colors.accentBg : colors.surface2,
          shape: AppShape.outlined(
            AppRadius.block,
            selected ? colors.chipBorderSelected : colors.hairline,
          ),
        ),
        child: Center(
          widthFactor: 1,
          child: Text(
            '全部',
            style: TextStyle(
              fontSize: AppFontSize.label,
              height: 1,
              letterSpacing: 0.1,
              color: selected ? colors.accent : colors.secondary,
              fontWeight: selected ? AppWeight.medium : AppWeight.regular,
            ),
          ),
        ),
      ),
    );
  }
}

/// 空状态。
///
/// 画一个「空白卡片 + 一根光标」而不是插画：一是没有图片资源，
/// 二是这个意象本身就在说「这里等你写第一句」。
class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.searching});

  final bool searching;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);

    if (searching) {
      return const AppEmptyState(
        icon: Icons.search_off_rounded,
        title: '没有匹配的小记',
        hint: '换个关键词试试',
      );
    }

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 52,
            height: 66,
            decoration: ShapeDecoration(
              shape: AppShape.outlined(
                AppRadius.block,
                colors.chipBorder,
                width: 1.2,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Container(
                  width: 26,
                  height: 1.5,
                  color: colors.dividerStrong,
                ),
                const SizedBox(height: 6),
                Container(
                  width: 26,
                  height: 1.5,
                  color: colors.dividerStrong,
                ),
                const SizedBox(height: 8),
                Container(
                  width: 1.5,
                  height: 12,
                  color: colors.accent,
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Text(
            '还没有小记',
            style: TextStyle(
              fontSize: AppFontSize.subtitle,
              fontWeight: AppWeight.medium,
              letterSpacing: 0.2,
              color: colors.text,
            ),
          ),
          const SizedBox(height: AppSpace.md),
          Text(
            '点右下角的笔开始',
            style: TextStyle(
              fontSize: AppFontSize.labelLg,
              height: 1.75,
              color: colors.secondary,
            ),
          ),
          Text(
            '或从桌面小组件直接记录',
            style: TextStyle(
              fontSize: AppFontSize.labelLg,
              height: 1.75,
              color: colors.secondary,
            ),
          ),
          // 空态是唯一不打扰的"教学位"：提前告诉用户卡片上能做什么，
          // 否则置顶/标签这些能力很难被自己发现。入口是卡片右下角的
          // 可见「⋯」（长按卡片仍可唤出同一张菜单）。
          Text(
            '写下后点「⋯」可置顶、加标签',
            style: TextStyle(
              fontSize: AppFontSize.labelLg,
              height: 1.75,
              color: colors.tertiary,
            ),
          ),
        ],
      ),
    );
  }
}

/// 「错过的提醒」汇总弹层已随提醒功能一并移除。
