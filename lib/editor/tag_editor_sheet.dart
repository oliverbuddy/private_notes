import 'package:flutter/material.dart';

import '../models/note.dart';
import '../theme/app_theme.dart';
import '../ui/app_field.dart';
import '../ui/pressable.dart';
import '../ui/show_sheet.dart';
import '../ui/tag_chip.dart';

/// 详情页「编辑标签」弹层：输入框只负责**新增**，已选标签单独一栏
/// 以彩色胶囊呈现（点一下取消），未选标签在「全部标签」里以中性胶囊
/// 呈现（点一下选中）。
///
/// 之前已选标签会回填进输入框（`旅行, 想法`），用户要删一个标签得手动
/// 删逗号和文字，既容易改坏又看不到候选（用户反馈）。后来改成候选区
/// 全部混排，标签一多就得滚动着找已选项 —— 这里按主流做法分区：
/// 已选在前、未选在后，互不打扰。
///
/// 布局从「标题 + 独立加号按钮 + 双栏标题 + 底部按钮」收成一条清晰的
/// 纵向节奏：标题 → 输入框（加号收进框内）→ 已选 N → 发丝线 →
/// 全部标签 → 底部按钮。胶囊与按钮都用连续圆角 + 细描边，和设置页的
/// 分组卡片同一套语言。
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
    final bool hasCandidates = selected.isNotEmpty || available.isNotEmpty;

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
              Text(
                '标签',
                style: AppText.sheetTitle.copyWith(color: colors.text),
              ),
              const SizedBox(height: AppSpace.md),
              // 输入与「添加」收进同一个框：不再让一个 44 方形蓝按钮
              // 和输入框并排抢视觉，也避免两者高度差半像素。
              AppTextField(
                controller: _input,
                autofocus: true,
                maxLength: 20,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _addFromInput(),
                hintText: '输入新标签，回车添加',
                suffixIcon: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _input,
                  builder: (BuildContext context, TextEditingValue value, _) {
                    final bool enabled = value.text.trim().isNotEmpty;
                    return Padding(
                      padding: const EdgeInsets.only(right: 7),
                      child: Tooltip(
                        message: '添加标签',
                        child: AppPressable(
                          onTap: enabled ? _addFromInput : null,
                          pressedScale: 0.92,
                          pressedOpacity: 0.85,
                          child: Container(
                            width: 34,
                            height: 34,
                            decoration: ShapeDecoration(
                              color: enabled
                                  ? colors.accent
                                  : Colors.transparent,
                              shape: AppShape.continuous(AppRadius.block),
                            ),
                            child: Icon(
                              Icons.add_rounded,
                              size: AppIcon.compact,
                              color: enabled ? colors.page : colors.tertiary,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              if (hasCandidates) ...<Widget>[
                const SizedBox(height: AppSpace.lg),
                // 内容区限高滚动：小屏 + 键盘弹出时不会把弹层撑出屏幕，
                // 底部按钮始终可见（不再用候选区内部的嵌套滚动）。
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        if (selected.isNotEmpty) ...<Widget>[
                          _SectionLabel(
                            label: '已选 ${selected.length}',
                            colors: colors,
                          ),
                          const SizedBox(height: AppSpace.sm),
                          Wrap(
                            spacing: AppSpace.sm,
                            runSpacing: AppSpace.sm,
                            children: <Widget>[
                              for (final String tag in selected)
                                TagCandidateChip(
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
                            trailing: '${available.length}',
                            colors: colors,
                          ),
                          const SizedBox(height: AppSpace.sm),
                          Wrap(
                            spacing: AppSpace.sm,
                            runSpacing: AppSpace.sm,
                            children: <Widget>[
                              for (final String tag in available)
                                TagCandidateChip(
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
              ] else ...<Widget>[
                const SizedBox(height: AppSpace.lg),
                Text(
                  '还没有标签，输入后回车即可添加',
                  style: AppText.caption.copyWith(color: colors.tertiary),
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

/// 分组小标题：12 号中等字重 + 0.2 字距，右侧可带数量，
/// 与设置页分组标题同一节奏，让「已选 / 全部」两栏看起来是两块内容。
class _SectionLabel extends StatelessWidget {
  const _SectionLabel({
    required this.label,
    required this.colors,
    this.trailing,
  });

  final String label;
  final String? trailing;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(
            label,
            style: AppText.caption.copyWith(
              color: colors.secondary,
              fontWeight: AppWeight.medium,
              letterSpacing: 0.2,
            ),
          ),
        ),
        if (trailing != null)
          Text(
            trailing!,
            style: AppText.caption.copyWith(color: colors.tertiary),
          ),
      ],
    );
  }
}
