import 'package:flutter/material.dart';

import '../models/note.dart';
import 'action_sheet.dart';

/// 按使用场景提供两份扁平菜单，执行逻辑留在各自页面。
///
/// 首页专注快速整理与转发；详情专注这篇内容的完整操作。锁定笔记不提供
/// 整篇分享，避免内容一键流出。删除固定最后且为危险色。
List<SheetAction<String>> buildNoteActions(
  Note note, {
  bool detail = false,
}) {
  if (!detail) {
    return <SheetAction<String>>[
      SheetAction<String>(
        value: 'pin',
        label: note.pinned ? '取消置顶' : '置顶',
        icon: Icons.push_pin_outlined,
        selected: note.pinned,
      ),
      const SheetAction<String>(
        value: 'tags',
        label: '编辑标签',
        icon: Icons.sell_outlined,
      ),
      if (!note.locked)
        const SheetAction<String>(
          value: 'shareImage',
          label: '分享为图片',
          icon: Icons.share_outlined,
        ),
      SheetAction<String>(
        value: 'lock',
        label: note.locked ? '取消锁定' : '锁定笔记',
        icon: note.locked ? Icons.lock_open_outlined : Icons.lock_outline_rounded,
      ),
      const SheetAction<String>(
        value: 'delete',
        label: '删除',
        icon: Icons.delete_outline_rounded,
        destructive: true,
      ),
    ];
  }

  return <SheetAction<String>>[
    SheetAction<String>(
      value: 'pin',
      label: note.pinned ? '取消置顶' : '置顶',
      icon: Icons.push_pin_outlined,
      selected: note.pinned,
    ),
    const SheetAction<String>(
      value: 'copy',
      label: '复制文本',
      icon: Icons.content_copy_outlined,
    ),
    if (!note.locked)
      const SheetAction<String>(
        value: 'shareImage',
        label: '分享为图片',
        icon: Icons.share_outlined,
      ),
    if (!note.locked)
      const SheetAction<String>(
        value: 'shareMarkdown',
        label: '分享 Markdown 文件',
        icon: Icons.description_outlined,
      ),
    const SheetAction<String>(
      value: 'history',
      label: '历史版本',
      icon: Icons.history_rounded,
    ),
    SheetAction<String>(
      value: 'lock',
      label: note.locked ? '取消锁定' : '锁定笔记',
      icon: note.locked ? Icons.lock_open_outlined : Icons.lock_outline_rounded,
    ),
    const SheetAction<String>(
      value: 'delete',
      label: '删除',
      icon: Icons.delete_outline_rounded,
      destructive: true,
    ),
  ];
}
