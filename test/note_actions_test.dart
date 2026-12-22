import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/models/note.dart';
import 'package:xiaoji/ui/note_actions.dart';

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

  test('首页菜单只保留高频 5 项', () {
    final actions = buildNoteActions(note());
    expect(
      actions.map((action) => action.value).toList(),
      <String>['pin', 'tags', 'shareImage', 'lock', 'delete'],
    );
    expect(actions.last.destructive, isTrue);
  });

  test('首页锁定笔记不提供分享入口', () {
    expect(
      buildNoteActions(note(locked: true)).map((action) => action.value).toList(),
      <String>['pin', 'tags', 'lock', 'delete'],
    );
  });

  test('详情菜单完整保留 7 项且没有二级菜单', () {
    final actions = buildNoteActions(
      note(pinned: true, tags: const <String>['工作']),
      detail: true,
    );
    expect(
      actions.map((action) => action.value).toList(),
      <String>[
        'pin',
        'copy',
        'shareImage',
        'shareMarkdown',
        'history',
        'lock',
        'delete',
      ],
    );
    expect(actions.any((action) => action.value == 'tags'), isFalse);
    expect(actions.any((action) => action.value == 'share'), isFalse);
    expect(actions.any((action) => action.value == 'source'), isFalse);
    expect(actions.any((action) => action.value == 'syntax'), isFalse);
  });

  test('详情锁定笔记只移除两项分享', () {
    expect(
      buildNoteActions(note(locked: true), detail: true)
          .map((action) => action.value)
          .toList(),
      <String>['pin', 'copy', 'history', 'lock', 'delete'],
    );
  });
}
