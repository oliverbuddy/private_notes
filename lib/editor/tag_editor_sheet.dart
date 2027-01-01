import 'package:flutter/material.dart';

import '../models/note.dart';
import '../theme/app_theme.dart';
import '../ui/app_field.dart';
import '../ui/pressable.dart';
import '../ui/show_sheet.dart';
import '../ui/tag_chip.dart';

/// 详情页「编辑标签」弹层：输入框只负责**新增**，已选标签与未选候选
/// 共用同一片胶囊区 —— 已选带标签本色底 + ×（点一下取消），未选是中性
/// 底 + 色点（点一下选中）。
///
/// 之前已选标签会回填进输入框（`旅行, 想法`），用户要删一个标签得手动
/// 删逗号和文字，既容易改坏又看不到候选（用户反馈）。这里已选始终排在
/// 最前面，未选跟在后面，互不打扰。
///
/// 布局刻意压紧：标题行右侧直接放「取消 / 完成」，去掉分组标题、分隔线
/// 与底部按钮行；输入框与「添加」合并成一行，胶囊区限高滚动。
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
    // 未选候选：已选的不再重复出现，少滚动、也更清楚。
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
            0,
            AppSpace.page,
            AppSpace.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Text(
                    '标签',
                    style: AppText.sheetTitle.copyWith(color: colors.text),
                  ),
                  if (selected.isNotEmpty) ...<Widget>[
                    const SizedBox(width: AppSpace.sm),
                    Text(
                      '已选 ${selected.length}',
                      style: AppText.meta.copyWith(color: colors.tertiary),
                    ),
                  ],
                  const Spacer(),
                  _HeaderAction(
                    label: '取消',
                    color: colors.secondary,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  _HeaderAction(
                    label: '完成',
                    color: colors.accent,
                    onTap: _submit,
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.sm),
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
                const SizedBox(height: AppSpace.md),
                // 胶囊区限高滚动：小屏 + 键盘弹出时不会把弹层撑出屏幕。
                Flexible(
                  child: SingleChildScrollView(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: <Widget>[
                        for (final String tag in selected)
                          TagCandidateChip(
                            label: tag,
                            selected: true,
                            onTap: () => _toggle(tag),
                          ),
                        for (final String tag in available)
                          TagCandidateChip(
                            label: tag,
                            selected: false,
                            onTap: () => _toggle(tag),
                          ),
                      ],
                    ),
                  ),
                ),
              ] else ...<Widget>[
                const SizedBox(height: AppSpace.md),
                Text(
                  '还没有标签，输入后回车即可添加',
                  style: AppText.caption.copyWith(color: colors.tertiary),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 标题行里的文字动作（取消 / 完成）：不再占一整行底部按钮。
class _HeaderAction extends StatelessWidget {
  const _HeaderAction({
    required this.label,
    required this.color,
    required this.onTap,
  });

  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return AppPressable(
      onTap: onTap,
      pressedScale: 0.96,
      pressedOpacity: 0.7,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.sm,
          vertical: 10,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: AppFontSize.body,
            height: 1.2,
            fontWeight: AppWeight.medium,
            color: color,
          ),
        ),
      ),
    );
  }
}
