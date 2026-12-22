import 'package:flutter/material.dart';

import '../models/note.dart';
import '../theme/app_theme.dart';
import '../ui/app_field.dart';
import '../ui/pressable.dart';
import '../ui/show_sheet.dart';
import '../ui/tag_palette.dart';

/// 详情页「编辑标签」弹层：输入框只负责**新增**，已选标签单独一栏
/// 以彩色胶囊呈现（点一下取消），未选标签在「全部标签」里以中性胶囊
/// 呈现（点一下选中）。
///
/// 之前已选标签会回填进输入框（`旅行, 想法`），用户要删一个标签得手动
/// 删逗号和文字，既容易改坏又看不到候选（用户反馈）。后来改成候选区
/// 全部混排，标签一多就得滚动着找已选项 —— 这里按主流做法分区：
/// 已选在前、未选在后，互不打扰。
///
/// 视觉上两栏各自带一个 12 号分组标题、中间一条 0.5 发丝线，
/// 胶囊与按钮都用连续圆角 + 细描边，和设置页的分组卡片同一套语言。
Future<String?> showTagEditorSheet({
  required BuildContext context,
  required String initialText,
  required List<String> candidates,
}) {
  return showXiaojiSheet<String>(
    context: context,
    builder: (BuildContext sheetContext) {
      return _TagEditorSheet(
        initialText: initialText,
        candidates: candidates,
      );
    },
  );
}

class _TagEditorSheet extends StatefulWidget {
  const _TagEditorSheet({
    required this.initialText,
    required this.candidates,
  });

  final String initialText;
  final List<String> candidates;

  @override
  State<_TagEditorSheet> createState() => _TagEditorSheetState();
}

class _TagEditorSheetState extends State<_TagEditorSheet> {
  /// 已选标签。LinkedHashSet 语义：顺序稳定，保存后不会每次重排。
  late final Set<String> _selected =
      Set<String>.from(Note.parseTags(widget.initialText));

  /// 新增标签输入框：始终为空，提交后立刻清空（见 [_commitInput]）。
  late final TextEditingController _input = TextEditingController();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _toggle(String tag) {
    setState(() {
      if (!_selected.remove(tag)) {
        _selected.add(tag);
      }
    });
  }

  /// 把输入框内容并入已选：与读盘、标签管理共用同一套清洗规则，
  /// 支持逗号一次输入多个，自动去掉前导 `#`。
  void _commitInput() {
    final String raw = _input.text.trim();
    if (raw.isEmpty) {
      return;
    }
    for (final String tag in Note.parseTags(raw)) {
      _selected.add(tag);
    }
    _input.clear();
  }

  void _addFromInput() {
    setState(_commitInput);
  }

  void _submit() {
    // 输入框里还没回车的标签不能丢：完成时一并收下。
    _commitInput();
    Navigator.of(context).pop(_selected.join(', '));
  }

  @override
  Widget build(BuildContext context) {
    final AppColors colors = AppColors.of(context);
    final List<String> selected = _selected.toList(growable: false);
    // 未选候选：已选的不再重复出现在下面，少滚动、也更清楚。
    final List<String> available = widget.candidates
        .where((String tag) => !_selected.contains(tag))
        .toList(growable: false);

    return Padding(
      // 键盘是系统层，压得住 bottom sheet；让出 viewInsets 后输入框
      // 才会浮在键盘上沿，而不是被挡在键盘后面。
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.page,
            AppSpace.xs,
            AppSpace.page,
            AppSpace.lg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '标签',
                      style:
                          AppText.sheetTitle.copyWith(color: colors.text),
                    ),
                  ),
                  // 标题右侧显示已选数量：点选后不用去数胶囊也能确认。
                  if (selected.isNotEmpty)
                    Text(
                      '已选 ${selected.length}',
                      style: TextStyle(
                        fontSize: AppFontSize.meta,
                        color: colors.tertiary,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: AppSpace.md),
              Row(
                children: <Widget>[
                  Expanded(
                    child: AppTextField(
                      controller: _input,
                      autofocus: true,
                      maxLength: 20,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _addFromInput(),
                      hintText: '输入新标签，回车添加',
                    ),
                  ),
                  const SizedBox(width: AppSpace.sm),
                  // 回车与「添加」等价；输入为空时置灰，避免误点。
                  // 用 44 方形图标按钮和输入框等高，比默认 48 高的
                  // TextButton 更贴合这一行；曲线与按压都走全站统一入口。
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _input,
                    builder: (BuildContext context, TextEditingValue value, _) {
                      final bool enabled = value.text.trim().isNotEmpty;
                      return Tooltip(
                        message: '添加标签',
                        child: AppPressable(
                          onTap: enabled ? _addFromInput : null,
                          pressedScale: 0.98,
                          pressedOpacity: 0.9,
                          child: Container(
                            width: 44,
                            height: 44,
                            decoration: ShapeDecoration(
                              color: enabled ? colors.accent : colors.surface2,
                              shape: AppShape.outlined(
                                AppRadius.field,
                                enabled ? colors.accent : colors.hairline,
                              ),
                            ),
                            child: Icon(
                              Icons.add_rounded,
                              size: AppIcon.action,
                              color: enabled ? colors.page : colors.tertiary,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
              if (selected.isNotEmpty || available.isNotEmpty) ...<Widget>[
                const SizedBox(height: AppSpace.xl),
                // 内容区限高滚动：小屏 + 键盘弹出时不会把弹层撑出屏幕，
                // 底部按钮始终可见（不再用候选区内部的嵌套滚动）。
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        if (selected.isNotEmpty) ...<Widget>[
                          _SectionLabel(label: '已选标签', colors: colors),
                          const SizedBox(height: AppSpace.sm),
                          Wrap(
                            spacing: AppSpace.sm,
                            runSpacing: AppSpace.sm,
                            children: <Widget>[
                              for (final String tag in selected)
                                _TagCandidateChip(
                                  label: tag,
                                  selected: true,
                                  onTap: () => _toggle(tag),
                                ),
                            ],
                          ),
                        ],
                        if (available.isNotEmpty) ...<Widget>[
                          if (selected.isNotEmpty) ...<Widget>[
                            const SizedBox(height: AppSpace.lg),
                            Divider(
                              height: 0.5,
                              thickness: 0.5,
                              color: colors.divider,
                            ),
                            const SizedBox(height: AppSpace.lg),
                          ],
                          _SectionLabel(
                            label: '全部标签',
                            count: available.length,
                            colors: colors,
                          ),
                          const SizedBox(height: AppSpace.sm),
                          Wrap(
                            spacing: AppSpace.sm,
                            runSpacing: AppSpace.sm,
                            children: <Widget>[
                              for (final String tag in available)
                                _TagCandidateChip(
                                  label: tag,
                                  selected: false,
                                  onTap: () => _toggle(tag),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: AppSpace.xl),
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
                  const SizedBox(width: AppSpace.md),
                  Expanded(
                    child: AppSheetButton(
                      // 语义是「把标签加到这条小记」，不是保存正文（正文自动保存）。
                      label: '完成',
                      background: colors.accent,
                      foreground: colors.page,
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

/// 分组小标题：12 号三级文字 + 0.2 字距，右侧可带数量，
/// 与设置页分组标题同一节奏，让「已选 / 全部」两栏看起来是两块内容。
class _SectionLabel extends StatelessWidget {
  const _SectionLabel({
    required this.label,
    required this.colors,
    this.count,
  });

  final String label;
  final int? count;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(
            label,
            style: AppText.caption.copyWith(
              color: colors.tertiary,
              letterSpacing: 0.2,
            ),
          ),
        ),
        if (count != null)
          Text(
            '$count',
            style: AppText.caption.copyWith(color: colors.tertiary),
          ),
      ],
    );
  }
}

/// 候选标签 chip：已选用彩色（带 ×，点一下取消），未选用中性色
/// （带一个该标签的颜色圆点，点一下选中）。
///
/// 32 高连续圆角 + 0.5 细描边，与弹层按钮、输入框共用一套曲线；
/// 按压走 [AppPressable] 的整块蒙层，不引入 Material 水波纹。
class _TagCandidateChip extends StatelessWidget {
  const _TagCandidateChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final AppColors colors = AppColors.of(context);
    final TagTone tone = TagPalette.toneFor(label, colors);
    return AppPressable(
      onTap: onTap,
      pressedColor: AppPress.overlay(context),
      pressedScale: 0.98,
      pressedOpacity: 1,
      child: Container(
        height: 32,
        decoration: ShapeDecoration(
          color: selected ? tone.background : colors.surface2,
          shape: AppShape.outlined(
            AppRadius.block,
            selected ? tone.border : colors.hairline,
          ),
        ),
        child: Padding(
          padding: EdgeInsets.only(
            left: 10,
            right: selected ? 8 : 10,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              // 未选态留一个色点：标签颜色仍然一眼可辨，但整体是中性色。
              if (!selected) ...<Widget>[
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: tone.foreground,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Text(
                '#$label',
                style: TextStyle(
                  fontSize: AppFontSize.label,
                  height: 1,
                  letterSpacing: 0.1,
                  color: selected ? tone.foreground : colors.secondary,
                  fontWeight:
                      selected ? AppWeight.medium : AppWeight.regular,
                ),
              ),
              if (selected) ...<Widget>[
                const SizedBox(width: 5),
                Icon(
                  Icons.close_rounded,
                  size: AppIcon.badge,
                  color: tone.foreground.withValues(alpha: 0.8),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
