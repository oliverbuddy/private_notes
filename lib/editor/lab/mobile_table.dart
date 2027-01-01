import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:super_editor/super_editor.dart';

import '../../theme/app_theme.dart';
import '../../ui/app_field.dart';
import '../../ui/pressable.dart';
import '../../ui/show_sheet.dart';
import '../../ui/table_columns.dart';
import 'selection_toolbar.dart';
import 'table_editing.dart';

/// 手机端表格组件：按内容定列宽，超宽横向滚动，单元格文本可选中复制。
///
/// 内核的 `MarkdownTableComponent` 把整张表当成一个块来选中：
/// `IgnorePointer + SelectableBox` 会吞掉文本手势，单元格里的字既选不中
/// 也复制不了（手机端用户反馈的高频需求）。这里保留同样的 `Table` 布局
/// 与样式，只把单元格换成 [Text]，并用 [SelectionArea] 接管长按选词、
/// 拖手柄扩展与复制菜单。
///
/// 列宽走 [TableColumnSizer]（与主页列表预览、分享长图共用）：按内容定宽、
/// 封顶 156dp、不足正文宽时补满；超过正文宽时横向滚动，不压缩列宽。
class MobileTableComponentBuilder extends MarkdownTableComponentBuilder {
  const MobileTableComponentBuilder({this.editor}) : super();

  /// 传进来才允许「点单元格编辑」：没有编辑器（纯展示、测试）时表格
  /// 保持只读，点格子不弹任何东西。
  final Editor? editor;

  @override
  Widget? createComponent(
    SingleColumnDocumentComponentContext componentContext,
    SingleColumnLayoutComponentViewModel componentViewModel,
  ) {
    // createComponent 会被所有 builder 依次调用，必须按 ViewModel 类型过滤，
    // 否则会把别人的组件顶掉。
    if (componentViewModel is! MarkdownTableViewModel) {
      return null;
    }
    return MobileTable(
      componentKey: componentContext.componentKey,
      viewModel: componentViewModel,
      editor: editor,
    );
  }
}

/// 可选中复制文本的只读表格。
class MobileTable extends StatefulWidget {
  const MobileTable({
    super.key,
    required this.componentKey,
    required this.viewModel,
    this.editor,
  });

  /// 文档布局用来定位与测量这一块的 key，必须挂在最外层。
  final GlobalKey componentKey;

  final MarkdownTableViewModel viewModel;

  /// 非空时点单元格可以进编辑弹层；为空则整表只读。
  final Editor? editor;

  @override
  State<MobileTable> createState() => _MobileTableState();
}

class _MobileTableState extends State<MobileTable> {
  /// 本次按下期间是否由表格临时关掉了编辑器的长按选块。
  bool _suppressedEditorLongPress = false;

  @override
  void dispose() {
    // 页面在按住表格时被关闭的兜底：别把全局开关留在 true。
    _restoreEditorLongPress();
    super.dispose();
  }

  /// 表格按下时，临时关掉 super_editor 自己的长按选块。
  ///
  /// 内核的长按不是手势竞技场里的识别器，而是 `onTapDown` 之后直接起
  /// 500ms 定时器：它和 SelectionArea 的长按同时到点，谁先执行不稳定。
  /// 抢输的那次就会把整张表当成块选中、requestFocus 并把光标落到表格
  /// 下方，表现为「长按选单元格时页面隔三差五往下滚一下」。
  /// 内核提供了 `disableLongPressSelectionForSuperlist` 开关，这里只在
  /// 手指按在表格上的这段时间打开，抬起即恢复，不影响正文长按选词。
  void _suppressEditorLongPress() {
    // 内核这个开关被标记为 deprecated（issue #1547）：组件与文档手势都是
    // translucent，长按会同时触发两套逻辑。但它正是当前唯一可用的官方
    // 逃生口 —— 表格自己用 SelectionArea 处理长按，需要让内核那套让路。
    // ignore: deprecated_member_use
    if (!disableLongPressSelectionForSuperlist) {
      // ignore: deprecated_member_use
      disableLongPressSelectionForSuperlist = true;
      _suppressedEditorLongPress = true;
    }
  }

  void _restoreEditorLongPress() {
    if (_suppressedEditorLongPress) {
      // ignore: deprecated_member_use
      disableLongPressSelectionForSuperlist = false;
      _suppressedEditorLongPress = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // BoxComponent 只画不透明度，但它的 State 实现了 DocumentComponent：
    // 滚动定位、光标/选区几何都靠这个接口，不能换成裸 Widget。
    return BoxComponent(
      key: widget.componentKey,
      opacity: widget.viewModel.opacity,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => _suppressEditorLongPress(),
        onPointerUp: (_) => _restoreEditorLongPress(),
        onPointerCancel: (_) => _restoreEditorLongPress(),
        child: SelectionArea(
          // 表格是只读内容：长按只给「复制 / 全选」，并与正文长按共用
          // 同一套反色胶囊（[SelectionCapsule]），不再弹系统默认菜单。
          contextMenuBuilder: (
            BuildContext context,
            SelectableRegionState state,
          ) =>
              _TableSelectionMenu(state: state),
          child: _buildTable(context),
        ),
      ),
    );
  }

  /// 最近一次列宽测算的输入摘要与结果。
  ///
  /// 组件在选区变化、页面重建时会反复 build，逐格 `TextPainter` 测宽有
  /// 开销；内容和可用宽度没变就直接复用。
  String _layoutCacheKey = '';
  TableColumnLayout? _layoutCache;

  Widget _buildTable(BuildContext context) {
    final AppColors colors = AppColors.of(context);
    const double borderWidth = 1;
    // 外框必须画在裁剪层**外面**：Container 的 clipBehavior 把 ClipPath
    // 包在 DecoratedBox 里（container.dart 实测），裁剪边界和描边完全重合，
    // 单元格背景正好压掉整条 1px 描边 —— 用户看到的就是「没有边框、
    // 没有圆角」。这里描边由 DecoratedBox 画，正文内容再内缩 [borderWidth]
    // 交给 ClipRRect 圆角裁剪。
    // 外框用 dividerStrong（实色）比内网格 divider（半透明）重一档，
    // 圆角才有对比度。
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadius.block),
        border: Border.all(color: colors.dividerStrong, width: borderWidth),
      ),
      child: Padding(
        padding: const EdgeInsets.all(borderWidth),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.block - borderWidth),
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) =>
                _buildContent(
              context,
              constraints.hasBoundedWidth
                  ? constraints.maxWidth
                  : double.infinity,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context, double availableWidth) {
    final MarkdownTableViewModel viewModel = widget.viewModel;
    final AppColors colors = AppColors.of(context);
    final TableBorder? source = viewModel.border;
    final BorderSide innerSide = source?.horizontalInside ??
        BorderSide(color: colors.dividerStrong, width: 0.8);
    final List<List<MarkdownTableCellViewModel>> rows = viewModel.cells;
    final int columns = rows.fold<int>(
      0,
      (int max, List<MarkdownTableCellViewModel> row) =>
          row.length > max ? row.length : max,
    );
    final bool fitToWidth = TableLayoutScope.fitToWidthOf(context);
    final TextScaler textScaler = MediaQuery.textScalerOf(context);

    // 列宽测算只依赖「每格文字（含样式）+ 内边距 + 字号 + 系统字体缩放」，
    // 这些没变就不用重量。
    final StringBuffer cacheKey = StringBuffer()
      ..write(availableWidth)
      ..write('/')
      ..write(fitToWidth)
      ..write('/')
      ..write(textScaler.scale(1))
      ..write('/');
    for (final List<MarkdownTableCellViewModel> row in rows) {
      for (final MarkdownTableCellViewModel cell in row) {
        cacheKey
          ..write(cell.padding.horizontal)
          ..write('|')
          ..write(cell.textStyleBuilder(const <Attribution>{}).fontSize)
          ..write('|')
          // 带上样式：单元格里加粗 / 去掉粗体后文字宽度会变。
          ..write(cell.text)
          ..write('\n');
      }
    }
    final String key = cacheKey.toString();
    TableColumnLayout layout;
    if (key == _layoutCacheKey && _layoutCache != null) {
      layout = _layoutCache!;
    } else {
      layout = _measure(context, rows, columns, availableWidth, fitToWidth);
      _layoutCacheKey = key;
      _layoutCache = layout;
    }

    final Widget table = SizedBox(
      width: layout.total,
      child: Table(
        border: TableBorder(
          horizontalInside: innerSide,
          verticalInside: source?.verticalInside ?? innerSide,
        ),
        columnWidths: <int, TableColumnWidth>{
          for (var i = 0; i < columns; i++)
            i: FixedColumnWidth(layout.widths[i]),
        },
        children: <TableRow>[
          for (var r = 0; r < rows.length; r++)
            _buildRow(context, rows[r], r),
        ],
      ),
    );
    // 放得下就原样铺满正文宽；放不下横向滚动，不压缩列宽（主流做法）。
    if (!layout.overflows(availableWidth)) {
      return table;
    }
    return SingleChildScrollView(scrollDirection: Axis.horizontal, child: table);
  }

  TableColumnLayout _measure(
    BuildContext context,
    List<List<MarkdownTableCellViewModel>> rows,
    int columns,
    double availableWidth,
    bool fitToWidth,
  ) {
    final TextDirection direction = Directionality.of(context);
    // 与格子里的 Text.rich 一样跟随系统字体缩放，否则放大字体后量出的
    // 列宽偏窄，文字会被挤成多余的换行。
    final TextScaler textScaler = MediaQuery.textScalerOf(context);
    final List<double> natural = List<double>.filled(columns, 0);
    double minWidth = 0;
    for (final List<MarkdownTableCellViewModel> row in rows) {
      for (var i = 0; i < row.length && i < columns; i++) {
        final MarkdownTableCellViewModel cell = row[i];
        final TextStyle style = cell.textStyleBuilder(const <Attribution>{});
        final TextPainter painter = TextPainter(
          text: _measurableSpan(_cellSpan(context, cell)),
          textDirection: direction,
          textScaler: textScaler,
        )..layout();
        natural[i] =
            math.max(natural[i], painter.width + cell.padding.horizontal);
        painter.dispose();
        minWidth = math.max(
          minWidth,
          TableColumnSizer.minColumnWidthFor(
            style,
            cell.padding,
            textScaler: textScaler,
          ),
        );
      }
    }
    return TableColumnSizer.resolve(
      naturalWidths: natural,
      availableWidth: availableWidth,
      minWidth: minWidth,
      columnCap: TableColumnSizer.columnCapFor(availableWidth),
      fitToWidth: fitToWidth,
    );
  }

  TableRow _buildRow(
    BuildContext context,
    List<MarkdownTableCellViewModel> row,
    int rowIndex,
  ) {
    // 同一行各格底色相同时画在整行上：底色画在单元格自己的内容盒上，
    // 高度只到文字，同一行里别的格子换行把行高撑高后，没换行的格子
    // 下面就会露白（表头最明显）。
    final BoxDecoration? rowDecoration = _uniformDecoration(row);
    return TableRow(
      decoration: rowDecoration,
      children: <Widget>[
        for (var c = 0; c < row.length; c++)
          TableCell(
            verticalAlignment: rowIndex == 0
                ? TableCellVerticalAlignment.middle
                : TableCellVerticalAlignment.top,
            child: DecoratedBox(
              decoration: rowDecoration != null
                  ? const BoxDecoration()
                  : row[c].decoration ?? const BoxDecoration(),
              child: Padding(
                padding: row[c].padding,
                child: _buildCell(context, row[c], rowIndex, c),
              ),
            ),
          ),
      ],
    );
  }

  /// 单元格本体：只读时是一段 [Text.rich]；给了 editor 时点一下进编辑弹层。
  ///
  /// 手势只加在格子内，长按选词/复制仍然由外层 [SelectionArea] 处理：
  /// 点按与长按是两个识别器，互不抢占。
  Widget _buildCell(
    BuildContext context,
    MarkdownTableCellViewModel cell,
    int rowIndex,
    int columnIndex,
  ) {
    final Widget text = Text.rich(
      _cellSpan(context, cell),
      // 表头统一左对齐：内核解析 Markdown 表格时把表头硬编码成居中，
      // 而数据行默认左对齐、主页卡片预览也是左对齐 —— 表头居中会像
      // 另一套排版。对齐到同一条左缘后，两处表格看起来才是同一张表。
      textAlign: rowIndex == 0 ? TextAlign.left : cell.textAlign,
    );
    if (widget.editor == null) {
      return text;
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openCellEditor(rowIndex, columnIndex),
      child: text,
    );
  }

  /// 点单元格：弹出「编辑单元格」弹层，并在里面提供增删行列。
  ///
  /// 表格在文档里是只读节点，所有改动都走 [TableEditing] 生成新节点 +
  /// `ReplaceNodeRequest` 整块替换，所以每次操作只占一步撤销。
  Future<void> _openCellEditor(int rowIndex, int columnIndex) async {
    final Editor? editor = widget.editor;
    if (editor == null) {
      return;
    }
    final TableBlockNode? table = _tableNode(editor);
    if (table == null ||
        rowIndex >= table.rowCount ||
        columnIndex >= table.columnCount) {
      return;
    }
    final String initialText =
        table.getCell(rowIndex: rowIndex, columnIndex: columnIndex)
            .text
            .toPlainText();
    final _TableCellResult? result = await showXiaojiSheet<_TableCellResult>(
      context: context,
      builder: (BuildContext sheetContext) => _TableCellSheet(
        initialText: initialText,
        rowIndex: rowIndex,
        columnIndex: columnIndex,
        rowCount: table.rowCount,
        columnCount: table.columnCount,
      ),
    );
    if (result == null || !mounted) {
      return;
    }
    // 弹层期间文档可能被撤销或历史版本整体替换：按 id 重新取一次，
    // 拿旧节点做替换会把中间那次修改覆盖掉。
    final DocumentNode? node =
        editor.document.getNodeById(widget.viewModel.nodeId);
    if (node is! TableBlockNode) {
      return;
    }

    if (result.action == _TableCellAction.deleteTable) {
      final ParagraphNode replacement = ParagraphNode(
        id: Editor.createNodeId(),
        text: AttributedText(''),
      );
      editor.execute(<EditRequest>[
        ReplaceNodeRequest(existingNodeId: node.id, newNode: replacement),
        // 表格换段落后光标必须落到新段落上：原选区指向已不存在的节点，
        // 后续输入会直接把文档写坏（内核实测）。
        ChangeSelectionRequest(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: replacement.id,
              nodePosition: const TextNodePosition(offset: 0),
            ),
          ),
          SelectionChangeType.insertContent,
          SelectionReason.userInteraction,
        ),
      ]);
      return;
    }

    // 先落文字，再做结构变更：用户改了内容又顺手插一行时，改动不该丢。
    TableBlockNode updated = TableEditing.withCellText(
      node,
      row: rowIndex,
      column: columnIndex,
      text: result.text,
    );
    updated = switch (result.action) {
      _TableCellAction.save => updated,
      _TableCellAction.insertRowAbove => TableEditing.insertRow(updated, rowIndex),
      _TableCellAction.insertRowBelow =>
        TableEditing.insertRow(updated, rowIndex + 1),
      _TableCellAction.deleteRow => TableEditing.deleteRow(updated, rowIndex),
      _TableCellAction.insertColumnLeft =>
        TableEditing.insertColumn(updated, columnIndex),
      _TableCellAction.insertColumnRight =>
        TableEditing.insertColumn(updated, columnIndex + 1),
      _TableCellAction.deleteColumn =>
        TableEditing.deleteColumn(updated, columnIndex),
      _TableCellAction.deleteTable => updated,
    };
    if (identical(updated, node)) {
      return;
    }
    editor.execute(<EditRequest>[
      ReplaceNodeRequest(existingNodeId: node.id, newNode: updated),
    ]);
  }

  /// 按 id 取当前的表格节点；文档已被替换时返回 null。
  TableBlockNode? _tableNode(Editor editor) {
    final DocumentNode? node =
        editor.document.getNodeById(widget.viewModel.nodeId);
    return node is TableBlockNode ? node : null;
  }

  BoxDecoration? _uniformDecoration(List<MarkdownTableCellViewModel> row) {
    if (row.isEmpty) {
      return null;
    }
    final BoxDecoration? first = row.first.decoration;
    for (final MarkdownTableCellViewModel cell in row) {
      if (cell.decoration != first) {
        return null;
      }
    }
    return first;
  }

  /// 能交给 `TextPainter` 测量的版本：`WidgetSpan` 量不了（会抛断言），
  /// 按一个字宽占位。
  InlineSpan _measurableSpan(InlineSpan span) {
    if (span is TextSpan) {
      final List<InlineSpan>? children = span.children;
      return TextSpan(
        text: span.text,
        style: span.style,
        children: children == null
            ? null
            : <InlineSpan>[
                for (final InlineSpan child in children) _measurableSpan(child),
              ],
      );
    }
    return const TextSpan(text: '□');
  }

  /// 单元格的富文本 span（样式来自表格样式表）。
  TextSpan _cellSpan(BuildContext context, MarkdownTableCellViewModel cell) {
    final InlineSpan span = cell.text.computeInlineSpan(
      context,
      cell.textStyleBuilder,
      widget.viewModel.inlineWidgetBuilders,
    );
    return span is TextSpan ? span : TextSpan(children: <InlineSpan>[span]);
  }
}

/// 单元格编辑弹层里能做的事。
enum _TableCellAction {
  save,
  insertRowAbove,
  insertRowBelow,
  deleteRow,
  insertColumnLeft,
  insertColumnRight,
  deleteColumn,
  deleteTable,
}

/// 弹层返回值：动作 + 输入框里的文字。
///
/// 结构操作也带上文字：用户改了内容又顺手插一行时，改的文字不该被丢掉。
class _TableCellResult {
  const _TableCellResult(this.action, this.text);

  final _TableCellAction action;
  final String text;
}

/// 单元格编辑弹层：改文字 + 增删行列 + 删除整张表。
///
/// 手机上不做「点进去就地输入」：表格是只读网格，就地编辑要自己接管
/// 焦点、输入法、换行与重新布局，任何一处没对齐都会出现「字飘到格子外」。
/// 弹层方案稳定，且一次只改一格，撤销粒度也清楚。
class _TableCellSheet extends StatefulWidget {
  const _TableCellSheet({
    required this.initialText,
    required this.rowIndex,
    required this.columnIndex,
    required this.rowCount,
    required this.columnCount,
  });

  final String initialText;
  final int rowIndex;
  final int columnIndex;
  final int rowCount;
  final int columnCount;

  @override
  State<_TableCellSheet> createState() => _TableCellSheetState();
}

class _TableCellSheetState extends State<_TableCellSheet> {
  static const double _actionWidth = 80;

  late final TextEditingController _controller =
      TextEditingController(text: widget.initialText);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _close(_TableCellAction action) {
    Navigator.of(context).pop(_TableCellResult(action, _controller.text));
  }

  @override
  Widget build(BuildContext context) {
    final AppColors colors = AppColors.of(context);
    final bool canDeleteRow = widget.rowCount > 1;
    final bool canDeleteColumn = widget.columnCount > 1;
    return Padding(
      // 键盘是系统层，压得住 bottom sheet；让出 viewInsets 后输入框才浮在
      // 键盘上沿，不被输入法挡住（与标签 / 链接弹层同一处理）。
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.page, 0, AppSpace.page, AppSpace.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: FittedBox(
                      alignment: Alignment.centerLeft,
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '第 ${widget.rowIndex + 1} 行 · 第 ${widget.columnIndex + 1} 列',
                        style: AppText.sheetTitle.copyWith(color: colors.text),
                      ),
                    ),
                  ),
                  AppPressable(
                    onTap: () => Navigator.of(context).pop(),
                    pressedScale: 0.96,
                    pressedOpacity: 0.7,
                    child: SizedBox(
                      width: _actionWidth,
                      height: AppSize.button,
                      child: Center(
                        child: Text(
                          '取消',
                          style: AppText.body.copyWith(
                            fontWeight: AppWeight.medium,
                            color: colors.secondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.sm),
              Row(
                spacing: AppSpace.sm,
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      autofocus: true,
                      minLines: 1,
                      maxLines: 3,
                      textInputAction: TextInputAction.newline,
                      style: AppText.body.copyWith(color: colors.text),
                      decoration: appFieldDecoration(context, hintText: '单元格内容')
                          .copyWith(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: AppSpace.sm,
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: _actionWidth,
                    child: AppSheetButton(
                      label: '保存',
                      background: colors.accent,
                      foreground: colors.page,
                      onTap: () => _close(_TableCellAction.save),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.sm),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '表格操作',
                      style: AppText.caption.copyWith(color: colors.secondary),
                    ),
                  ),
                  AppPressable(
                    onTap: () => _close(_TableCellAction.deleteTable),
                    pressedScale: 0.97,
                    pressedOpacity: 0.7,
                    child: SizedBox(
                      width: _actionWidth,
                      height: AppSize.button,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '删除表格',
                          style: TextStyle(
                            fontSize: AppFontSize.label,
                            fontWeight: AppWeight.medium,
                            color: colors.danger,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.xs),
              Row(
                spacing: AppSpace.sm,
                children: <Widget>[
                  Expanded(child: _op(Icons.arrow_upward_rounded, '上方插入行',
                      _TableCellAction.insertRowAbove)),
                  Expanded(child: _op(Icons.arrow_downward_rounded, '下方插入行',
                      _TableCellAction.insertRowBelow)),
                  SizedBox(
                    width: _actionWidth,
                    child: _op(Icons.delete_outline_rounded, '删除行',
                        canDeleteRow ? _TableCellAction.deleteRow : null),
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.sm),
              Row(
                spacing: AppSpace.sm,
                children: <Widget>[
                  Expanded(child: _op(Icons.arrow_back_rounded, '左侧插入列',
                      _TableCellAction.insertColumnLeft)),
                  Expanded(child: _op(Icons.arrow_forward_rounded, '右侧插入列',
                      _TableCellAction.insertColumnRight)),
                  SizedBox(
                    width: _actionWidth,
                    child: _op(Icons.delete_outline_rounded, '删除列',
                        canDeleteColumn ? _TableCellAction.deleteColumn : null),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 一个小号操作按钮：禁用态（最后一列/最后一行）置灰，而不是隐藏 ——
  /// 位置固定，用户下次找得到。
  Widget _op(IconData icon, String label, _TableCellAction? action) {
    final AppColors colors = AppColors.of(context);
    final bool enabled = action != null;
    return AppPressable(
      onTap: enabled ? () => _close(action) : null,
      enabled: enabled,
      pressedScale: 0.97,
      pressedOpacity: 0.7,
      child: Container(
        height: AppSize.button,
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs),
        decoration: ShapeDecoration(
          color: colors.surface2,
          shape: AppShape.outlined(
            AppRadius.block,
            enabled ? colors.divider : colors.hairline,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: AppSpace.xs,
          children: <Widget>[
            Icon(
              icon,
              size: AppIcon.inline,
              color: enabled ? colors.text : colors.tertiary,
            ),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  style: AppText.caption.copyWith(
                    color: enabled ? colors.text : colors.tertiary,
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

/// 表格单元格的选区菜单：只读内容，只给「复制 / 全选」。
///
/// 视觉与正文的 `XiaojiSelectionToolbar` 共用 [SelectionCapsule]（反色胶囊、
/// 同一套字号与内边距）。定位必须交给 [TextSelectionToolbar]：
/// `SelectableRegion` 把 `contextMenuBuilder` 的返回值直接塞进根 Overlay，
/// 不做任何锚点或尺寸约束 —— 裸 Widget 会被拉满整屏（用户反馈
/// 「菜单盖住整个屏幕」）。[TextSelectionToolbar] 负责上下避让、屏幕内
/// 夹取与超宽溢出，和框架默认菜单用的是同一套布局。
class _TableSelectionMenu extends StatelessWidget {
  const _TableSelectionMenu({required this.state});

  final SelectableRegionState state;

  @override
  Widget build(BuildContext context) {
    final MaterialLocalizations localizations =
        MaterialLocalizations.of(context);
    final TextSelectionToolbarAnchors anchors = state.contextMenuAnchors;

    return TextSelectionToolbar(
      anchorAbove: anchors.primaryAnchor,
      anchorBelow: anchors.secondaryAnchor ?? anchors.primaryAnchor,
      // 背景由胶囊自己画，别再叠一层默认的浅色菜单底板。
      toolbarBuilder: (BuildContext context, Widget child) => child,
      children: <Widget>[
        SelectionCapsule(
          key: const ValueKey<String>('table-selection-menu'),
          actions: <SelectionCapsuleAction>[
            SelectionCapsuleAction(
              localizations.copyButtonLabel,
              // 自定义菜单里复制没有替代接口；官方默认菜单内部同样调用它。
              // ignore: deprecated_member_use
              () => state.copySelection(SelectionChangedCause.toolbar),
            ),
            SelectionCapsuleAction(
              localizations.selectAllButtonLabel,
              () => state.selectAll(SelectionChangedCause.toolbar),
            ),
          ],
        ),
      ],
    );
  }
}
