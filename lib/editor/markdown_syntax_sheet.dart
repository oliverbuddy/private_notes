import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../ui/show_sheet.dart';

/// Markdown 语法速查：只读弹层，按「块级 / 行内」两栏列出小记支持的写法。
///
/// 竞品（Typora 的 Markdown Reference、语雀的帮助页）都有这样一个入口。
/// 小记支持的扩展语法（`==高亮==`、嵌套引用、对齐表格、手打标记自动成型）
/// 光靠工具条是发现不了的 —— 用户只会用到「加粗」和「列表」。
Future<void> showMarkdownSyntaxSheet(BuildContext context) {
  return showXiaojiSheet<void>(
    context: context,
    builder: (BuildContext sheetContext) => const _MarkdownSyntaxSheet(),
  );
}

/// 一条语法：左边是源码写法，右边是一句话说明。
class _SyntaxEntry {
  const _SyntaxEntry(this.code, this.description);

  final String code;
  final String description;
}

const List<_SyntaxEntry> _blockEntries = <_SyntaxEntry>[
  _SyntaxEntry('# 标题', '一级标题，最多六级（# 的个数就是层级）'),
  _SyntaxEntry('> 引用', '引用；写 > > 就是第二层嵌套'),
  _SyntaxEntry('- 项目', '无序列表，也可以用 * 或 +'),
  _SyntaxEntry('1. 项目', '有序列表，编号从你写的数字开始'),
  _SyntaxEntry('- [ ] 待办', '待办清单；- [x] 表示已完成'),
  _SyntaxEntry('```dart', '代码块；围栏后面写语言，会显示语言标签'),
  _SyntaxEntry('---', '分隔线'),
  _SyntaxEntry('| 表头 | 格 |', '表格；第二行写 | --- | 分隔，:---: 表示居中'),
];

const List<_SyntaxEntry> _inlineEntries = <_SyntaxEntry>[
  _SyntaxEntry('**加粗**', '加粗'),
  _SyntaxEntry('*斜体*', '斜体（仅兼容旧笔记，工具条不提供入口）'),
  _SyntaxEntry('~~删除线~~', '删除线'),
  _SyntaxEntry('`行内码`', '行内代码，等宽字体'),
  _SyntaxEntry('==高亮==', '高亮底色（小记扩展）'),
  _SyntaxEntry('[文字](链接)', '链接；直接写 https://… 也会自动识别'),
  _SyntaxEntry('![说明](图片)', '图片；说明文字在图打不开时顶替显示'),
];

class _MarkdownSyntaxSheet extends StatelessWidget {
  const _MarkdownSyntaxSheet();

  @override
  Widget build(BuildContext context) {
    final AppColors colors = AppColors.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              'Markdown 语法',
              style: AppText.sheetTitle.copyWith(color: colors.text),
            ),
            const SizedBox(height: 10),
            ConstrainedBox(
              // 最多占六成屏：内容再长也滚动，关闭按钮永远留在原地。
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.6,
              ),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    _section(colors, '块级'),
                    for (final _SyntaxEntry entry in _blockEntries)
                      _row(colors, entry),
                    const SizedBox(height: 6),
                    _section(colors, '行内'),
                    for (final _SyntaxEntry entry in _inlineEntries)
                      _row(colors, entry),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: colors.surface2,
                        borderRadius: BorderRadius.circular(AppRadius.block),
                      ),
                      child: Text(
                        '手打块级标记后敲空格、行内标记敲完闭合符号，'
                        '就会立刻成型，标记字符不会留在正文里。'
                        '列表里回车继续下一项，空项再回车退出；'
                        '底部的缩进按钮可以嵌套列表。',
                        style: TextStyle(
                          fontSize: AppFontSize.meta,
                          height: 1.7,
                          color: colors.secondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: AppSize.button,
              child: FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('知道了'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _section(AppColors colors, String title) {
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 6),
      child: Text(
        title,
        style: TextStyle(
          fontSize: AppFontSize.label,
          fontWeight: AppWeight.medium,
          height: 1.2,
          color: colors.secondary,
        ),
      ),
    );
  }

  Widget _row(AppColors colors, _SyntaxEntry entry) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            entry.code,
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: AppFontSize.labelLg,
              height: 1.3,
              color: colors.accent,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            entry.description,
            style: TextStyle(
              fontSize: AppFontSize.meta,
              height: 1.4,
              color: colors.secondary,
            ),
          ),
        ],
      ),
    );
  }
}
