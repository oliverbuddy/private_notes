import 'package:flutter/material.dart';
import 'package:follow_the_leader/follow_the_leader.dart';
import 'package:super_editor/super_editor.dart';

import '../../theme/app_theme.dart';
import '../../ui/pressable.dart';

/// 小记的 Android 选择工具条（中文）。
///
/// 为什么不用 super_editor 内建的 `DefaultAndroidEditorToolbar`：它内部的
/// `AndroidTextEditingFloatingToolbar` 把按钮文案写死英文（Copy/Paste/
/// Select All，源码实测），且 SuperEditor 的 `androidToolbarBuilder` 公开
/// 参数在 0.3.0-dev.52 是死参数。而 `SuperEditorAndroidControlsController
/// .toolbarBuilder` 是活的（OverlayManager 优先取它），所以从这里注入。
///
/// 观感：深色胶囊浮在选区上方（微信/语雀同款），文案走系统中文本地化。
/// 定位与屏幕边界避让由内核的 Follower 体系负责（toolbarBuilder 外层已包）。
class XiaojiSelectionToolbar extends StatefulWidget {
  const XiaojiSelectionToolbar({
    super.key,
    required this.floatingToolbarKey,
    required this.focalPoint,
    required this.editorOps,
    required this.controls,
    this.onPaste,
    this.onCopied,
  });

  final Key floatingToolbarKey;
  final LeaderLink focalPoint;
  final CommonEditorOperations editorOps;
  final SuperEditorAndroidControlsController controls;

  /// 智能粘贴（Markdown / HTML）。为空时退回内核默认粘贴。
  final Future<bool> Function()? onPaste;

  /// 复制 / 剪切之后的通知：页面借此重新探测剪贴板，刷新「粘贴」胶囊。
  final VoidCallback? onCopied;

  @override
  State<XiaojiSelectionToolbar> createState() =>
      _XiaojiSelectionToolbarState();
}

class _XiaojiSelectionToolbarState extends State<XiaojiSelectionToolbar> {
  bool _isAbove = true;

  @override
  void initState() {
    super.initState();
    widget.focalPoint.addListener(_onFocalPointChange);
  }

  @override
  void didUpdateWidget(XiaojiSelectionToolbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focalPoint != widget.focalPoint) {
      oldWidget.focalPoint.removeListener(_onFocalPointChange);
      widget.focalPoint.addListener(_onFocalPointChange);
    }
  }

  @override
  void dispose() {
    widget.focalPoint.removeListener(_onFocalPointChange);
    super.dispose();
  }

  /// 工具条出现在锚点上方还是下方（照抄官方实现：比较渲染框与锚点偏移）。
  void _onFocalPointChange() {
    final leader = widget.focalPoint.leader;
    if (leader == null) {
      return;
    }
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) {
      return;
    }
    final isAbove = box.localToGlobal(Offset.zero).dy < leader.offset.dy;
    if (isAbove != _isAbove) {
      setState(() => _isAbove = isAbove);
    }
  }

  @override
  Widget build(BuildContext context) {
    final localizations = MaterialLocalizations.of(context);

    void run(VoidCallback action) {
      action();
      widget.controls.hideToolbar();
    }

    void runAndNotify(VoidCallback action) {
      run(action);
      widget.onCopied?.call();
    }

    return KeyedSubtree(
      key: widget.floatingToolbarKey,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: SelectionCapsule(
          actions: <SelectionCapsuleAction>[
            SelectionCapsuleAction(
              localizations.copyButtonLabel,
              () => runAndNotify(widget.editorOps.copy),
            ),
            SelectionCapsuleAction(
              localizations.cutButtonLabel,
              () => runAndNotify(widget.editorOps.cut),
            ),
            SelectionCapsuleAction(localizations.pasteButtonLabel, () {
              final Future<bool> Function()? handler = widget.onPaste;
              if (handler == null) {
                run(widget.editorOps.paste);
                return;
              }
              // 先收起工具条再做异步读取：剪贴板读取会跨帧，工具条留在
              // 屏幕上会挡住粘贴结果。
              widget.controls.hideToolbar();
              handler();
            }),
            SelectionCapsuleAction(
              localizations.selectAllButtonLabel,
              () => run(widget.editorOps.selectAll),
            ),
          ],
        ),
      ),
    );
  }
}

/// 选区工具条上的一个按钮。
class SelectionCapsuleAction {
  const SelectionCapsuleAction(this.label, this.onTap);

  final String label;
  final VoidCallback onTap;
}

/// 反色胶囊工具条：正文长按与表格单元格长按共用同一套视觉。
///
/// 浅色页面黑胶囊白字、深色页面白胶囊黑字，无论笔记底色如何都够对比
/// （微信/语雀同款思路）。
///
/// 胶囊外壳必须自带 [Material]：`SelectableRegion` 的自定义菜单被放进
/// 根 Overlay，那条分支不在 Scaffold/Material 之下，`DefaultTextStyle`
/// 会回落到 WidgetsApp 的错误文本样式（等宽、48px、黄色双下划线），
/// `Text.style` 默认是合并继承，会把这些属性一起带进按钮文字。
class SelectionCapsule extends StatelessWidget {
  const SelectionCapsule({super.key, required this.actions});

  final List<SelectionCapsuleAction> actions;

  @override
  Widget build(BuildContext context) {
    final bool light = Theme.of(context).brightness == Brightness.light;
    final Color background = light ? Colors.black87 : Colors.white;
    final Color foreground = light ? Colors.white : Colors.black87;
    return Material(
      color: background,
      shape: AppShape.continuous(AppRadius.card),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (final SelectionCapsuleAction action in actions)
            AppPressable(
              onTap: action.onTap,
              pressedScale: 0.98,
              pressedOpacity: 0.65,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Text(
                  action.label,
                  style: TextStyle(
                    fontSize: AppFontSize.value,
                    color: foreground,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
