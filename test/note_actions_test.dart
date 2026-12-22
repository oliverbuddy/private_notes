import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/models/note.dart';
import 'package:xiaoji/ui/note_actions.dart';

/// 列表长按与详情「更多」共用 [buildNoteActions]，这里锁住两边的一致性：
/// 以后加动作只改一处，测试会提醒不要在两处各写一套。
///
/// 详情「更多」曾经有 9–10 项（导出类占 4 项 + 语法帮助），小屏要滚动；
/// 现在导出类收进「分享与导出」二级菜单，一级菜单最多 6 项。
void main() {
  Note note({
    bool pinned = false,
    bool locked = false,
    List<String> tags = const <String>[],
  }) => Note(
    id: 'n1',
    created: DateTime(2026, 11, 1),
    updated: DateTime(2026, 11, 2),
    pinned: pinned,
    locked: locked,
    tags: tags,
    body: '正文',
  );

  test('列表菜单：未锁定为 置顶/标签/分享图/分享 Markdown/锁定/删除', () {
    final actions = buildNoteActions(note());
    expect(
      actions.map((action) => action.value).toList(),
      <String>['pin', 'tags', 'shareImage', 'shareMarkdown', 'lock', 'delete'],
    );
    expect(actions.last.destructive, isTrue);
    expect(actions.first.selected, isFalse);
  });

  test('列表菜单：锁定笔记不提供分享图与分享 Markdown', () {
    final actions = buildNoteActions(note(locked: true));
    expect(
      actions.map((action) => action.value).toList(),
      <String>['pin', 'tags', 'lock', 'delete'],
    );
    expect(
      actions.firstWhere((action) => action.value == 'lock').label,
      '取消锁定',
    );
  });

  test('详情菜单：最多 6 项，导出类收进「分享与导出」', () {
    final detail = buildNoteActions(
      note(pinned: true, tags: const <String>['工作']),
      detail: true,
    );

    expect(
      detail.map((action) => action.value).toList(),
      <String>['pin', 'share', 'history', 'lock', 'delete'],
    );
    expect(detail.length, lessThanOrEqualTo(6));
    expect(
      detail.firstWhere((action) => action.value == 'share').label,
      '分享与导出',
    );
    expect(
      detail.any((action) => action.value == 'tags'),
      isFalse,
      reason: '详情页页脚与工具条已能编辑标签，菜单里不再重复第三个入口',
    );
    // 一级菜单不再平铺导出动作与语法帮助。
    for (final String value in <String>[
      'shareImage',
      'shareMarkdown',
      'copy',
      'source',
      'syntax',
    ]) {
      expect(
        detail.any((action) => action.value == value),
        isFalse,
        reason: '$value 不应再出现在详情一级菜单',
      );
    }
  });

  test('详情菜单：无标签时保留编辑标签入口，且仍不超过 6 项', () {
    final detail = buildNoteActions(note(), detail: true);
    expect(
      detail.map((action) => action.value).toList(),
      <String>['pin', 'tags', 'share', 'history', 'lock', 'delete'],
    );
    expect(
      detail.length,
      6,
      reason: '无标签时阅读态没有页脚入口，菜单必须能加第一个标签；上限 6 项',
    );
  });

  test('分享与导出二级菜单：未锁定 4 项，锁定只保留复制与查看源码', () {
    expect(
      buildShareExportActions(note()).map((action) => action.value).toList(),
      <String>['shareImage', 'shareMarkdown', 'copy', 'source'],
    );
    expect(
      buildShareExportActions(note(locked: true))
          .map((action) => action.value)
          .toList(),
      <String>['copy', 'source'],
      reason: '锁定笔记不提供整篇分享，但可以复制纯文本或查看源码',
    );
  });
}
