import 'package:flutter/material.dart';

import '../models/note.dart';
import 'action_sheet.dart';

/// 笔记动作菜单的唯一来源。
///
/// 列表长按与详情页「更多」共用这份定义，保证两处的图标、文案、顺序
/// 永远一致；执行逻辑仍留在各自页面（列表没有正文，做不了复制/历史）。
///
/// 规则：
/// - 高频动作在前，删除固定最后且为危险色；
/// - 锁定笔记不提供「分享为图片」「分享 Markdown」（正文在当前页面不可用）；
/// - [detail] 为 true 时：把「分享为图片 / 分享 Markdown / 复制文本 /
///   查看 Markdown」收进一个「分享与导出」二级菜单（见
///   [buildShareExportActions]），追加「历史版本」；有标签时去掉「编辑标签」
///   （页脚与工具条已有入口）。菜单最多 6 项，小屏一屏放下不用滚动。
///   语法速查是全局帮助、不是对这篇笔记的操作，已移到「关于」页。
List<SheetAction<String>> buildNoteActions(
  Note note, {
  bool detail = false,
}) {
  return <SheetAction<String>>[
    // 「已置顶」靠 selected 的主色 + 勾选表达，不混用实心图钉，
    // 否则同一张菜单里深浅轻重不一致。
    SheetAction<String>(
      value: 'pin',
      label: note.pinned ? '取消置顶' : '置顶',
      icon: Icons.push_pin_outlined,
      selected: note.pinned,
    ),
    // 加标签是唯一的组织动作，列表里必须能直接完成。详情页有标签时页脚
    // 与工具条已有入口，菜单不再重复第三次；无标签时页脚不占位，菜单
    // 仍保留这个阅读态入口，否则要先点进正文才能加第一个标签。
    if (!detail || note.tags.isEmpty)
      const SheetAction<String>(
        value: 'tags',
        label: '编辑标签',
        icon: Icons.sell_outlined,
      ),
    // 列表长按：分享是高频动作，直接给两个入口，不必再进二级。
    if (!detail && !note.locked)
      const SheetAction<String>(
        value: 'shareImage',
        label: '分享为图片',
        icon: Icons.share_outlined,
      ),
    // 文件内容就是正文的原始 Markdown 源码，不带任何附加信息。
    if (!detail && !note.locked)
      const SheetAction<String>(
        value: 'shareMarkdown',
        label: '分享 Markdown 文件',
        icon: Icons.description_outlined,
      ),
    if (detail) ...<SheetAction<String>>[
      // 详情页「更多」原来有 9–10 项，导出类占了 4 项；收成一个二级入口，
      // 菜单降到最多 6 项，一屏放下、不用滚动。
      const SheetAction<String>(
        value: 'share',
        label: '分享与导出',
        icon: Icons.ios_share_rounded,
      ),
      const SheetAction<String>(
        value: 'history',
        label: '历史版本',
        icon: Icons.history_rounded,
      ),
    ],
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

/// 详情页「分享与导出」二级菜单：把这篇笔记带出去，或查看它的源码。
///
/// 锁定笔记在详情页是验证身份后才打开的，但沿用旧规则不提供图片 /
/// Markdown 文件分享（避免整篇内容一键流出），只保留复制文本与查看源码。
List<SheetAction<String>> buildShareExportActions(Note note) {
  return <SheetAction<String>>[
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
      value: 'copy',
      label: '复制文本',
      icon: Icons.content_copy_outlined,
    ),
    // 只看不改：给用户一个「我的数据到底长什么样」的出口（Typora 的
    // 源码模式），也方便整篇复制到别处（弹层里带复制按钮）。
    const SheetAction<String>(
      value: 'source',
      label: '查看 Markdown',
      icon: Icons.code_rounded,
    ),
  ];
}
