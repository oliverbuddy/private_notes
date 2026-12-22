import 'dart:io';

import 'package:flutter/material.dart';

import '../models/note.dart';
import '../theme/app_theme.dart';
import '../ui/local_image.dart';
import '../ui/pressable.dart';
import '../ui/tile_more_button.dart';
import 'note_preview_cache.dart';
import '../util/date_format.dart';
import '../util/text_highlight.dart';

/// 紧凑密度的列表行。
///
/// **单行取首行**（定稿逻辑）：一行一条，时间右对齐。
/// 观感上的关键是底色：紧凑档整个列表铺 `colors.page`（浅色=白），
/// 近黑正文压在白底上才清晰 —— 之前直接坐在 pageAlt 米底上，
/// 文字和背景融成一片，整列看着发灰。时间用 secondary 而不是
/// tertiary（tertiary 在米/深底上都快看不见了）。
/// 不显示标签（这一档的唯一目标是**扫标题**），但保留一个 40dp 的
/// 首图缩略 + 图片总数；没有图但有附件时用回形针代替。
class NoteTileCompact extends StatelessWidget {
  const NoteTileCompact({
    super.key,
    required this.note,
    this.query = '',
    this.thumbnailPaths = const <String>[],
    this.imageCount = 0,
    this.hasAttachment = false,
    this.horizontalPadding = AppSpace.page,
    required this.onTap,
    required this.onLongPress,
    this.onMore,
  });
  final Note note;
  final String query;

  /// 左右内边距：窄屏由主页传入 12，与标题/卡片左缘对齐。
  final double horizontalPadding;

  /// 最多取第一张，紧凑档只放一个 40dp 的方块。
  final List<String> thumbnailPaths;

  /// 正文里的图片总数，用来在缩略图上盖 `+N`。
  final int imageCount;

  final bool hasAttachment;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  /// 行尾「⋯」的回调；为 null 时不显示按钮（测试里的纯展示用法）。
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    // 只取**首行**：把后续段落压成一行再截断，会让每条看起来
    // 都以「第一句的后半截」开头，扫读时反而更慢。
    // 锁定笔记内存里没有正文，只显示明文标题；旧数据回落到「已锁定」。
    // 搜索态例外：命中在很后面时，优先把命中那一行顶上来，否则这一行
    // 永远只露开头，用户看不出为什么命中。
    final NotePreviewData preview = notePreviewCache.of(note);
    final bool searching = query.trim().isNotEmpty;
    final String summary;
    if (note.locked) {
      summary = note.title.isEmpty ? '已锁定' : note.title;
    } else if (!searching) {
      summary = preview.firstLine;
    } else {
      summary =
          searchSnippet(preview.plainText, query, maxChars: 200).split('\n').first;
    }
    final style = TextStyle(
      fontSize: AppFontSize.summary,
      height: 1.4,
      color: colors.text,
      fontWeight: AppWeight.regular,
    );

    // 只有图片/附件、没有文字时把媒体挪到行首：
    // 否则左侧空一大块、内容挤在最右边，看起来像少了一条。
    final Widget? media = thumbnailPaths.isNotEmpty
        ? _CompactThumbnail(
            path: thumbnailPaths.first,
            hiddenCount: (imageCount - 1).clamp(0, 99),
          )
        : hasAttachment
            ? Icon(Icons.attach_file_rounded,
                size: AppIcon.inline, color: colors.secondary)
            : null;
    final bool leadMedia = media != null && summary.isEmpty;

    // 「⋯」叠在行尾、不参与行高：紧凑档纯文字行 46dp、带图行 64dp，
    // 40dp 的按钮都落在行内，密度不变。右侧多留 40dp 给按钮，
    // 时间不会滑到按钮底下。
    final Widget row = Padding(
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            12,
            onMore == null ? horizontalPadding : horizontalPadding + 40,
            12,
          ),
          child: Row(
            children: <Widget>[
              if (note.pinned)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Icon(Icons.push_pin_rounded,
                      size: AppIcon.badge, color: colors.accent),
                ),
              if (note.locked)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Icon(Icons.lock_outline_rounded,
                      size: AppIcon.badge, color: colors.secondary),
                ),
              if (leadMedia) ...<Widget>[
                media,
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: highlightSpans(
                      // 有图片/附件时不再写「（无正文）」：与舒适档一致，
                      // 右侧的缩略图本身就是内容。
                      text: summary.isEmpty
                          ? ((thumbnailPaths.isEmpty && !hasAttachment)
                              ? '（无正文）'
                              : '')
                          : summary,
                      query: query,
                      style: summary.isEmpty
                          ? style.copyWith(color: colors.secondary)
                          : style,
                      highlightColor: colors.searchHit,
                    ),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (!leadMedia && media != null) ...<Widget>[
                const SizedBox(width: 10),
                media,
              ],
              const SizedBox(width: 12),
              Text(
                formatListTime(note.updated),
                style: AppText.meta.copyWith(
                  color: colors.secondary,
                  fontWeight: AppWeight.medium,
                ),
              ),
            ],
          ),
        );

    return AppPressable(
      onTap: onTap,
      onLongPress: onLongPress,
      // 整行蒙层：文字不淡出，按下去是「这一行变灰」。
      pressedColor: AppPress.overlay(context),
      pressedOpacity: 1,
      pressedScale: 1,
      child: onMore == null
          ? row
          : Stack(
              children: <Widget>[
                row,
                Positioned(
                  right: horizontalPadding,
                  top: 0,
                  bottom: 0,
                  child: Center(child: TileMoreButton(onTap: onMore!)),
                ),
              ],
            ),
    );
  }
}

/// 紧凑档的单张缩略图：40dp 方格，多图时右下角盖 `+N`。
class _CompactThumbnail extends StatelessWidget {
  const _CompactThumbnail({required this.path, required this.hiddenCount});

  final String path;
  final int hiddenCount;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    // 40 而不是 44：行高 = 40 + 上下各 12 = 64，正好落在双行列表刻度上。
    const double size = 40;
    // 缩略图只按 40dp × dpr 解码，不再把整张原图读进内存。
    final int decodeExtent = localImageDecodeExtent(context, size, max: 1024);
    final Widget image = ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.thumb),
      child: Image.file(
        File(path),
        width: size,
        height: size,
        // 只限制宽度：同时给 cacheHeight 会把解码结果压成正方形，
        // 再 cover 到方格就出现拉伸变形（用户反馈）。
        cacheWidth: decodeExtent,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => Container(
          width: size,
          height: size,
          color: colors.surface2,
          alignment: Alignment.center,
          child: Icon(
            Icons.image_not_supported_outlined,
            size: AppIcon.inline,
            color: colors.tertiary,
          ),
        ),
      ),
    );
    if (hiddenCount <= 0) {
      return image;
    }
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          image,
          Align(
            alignment: Alignment.bottomRight,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
              decoration: BoxDecoration(
                color: const Color(0xFF000000).withValues(alpha: 0.55),
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(AppRadius.overlay),
                  bottomRight: Radius.circular(AppRadius.thumb),
                ),
              ),
              child: Text(
                '+$hiddenCount',
                style: const TextStyle(
                  fontSize: AppFontSize.tiny,
                  height: 1.1,
                  color: Color(0xFFFFFFFF),
                  fontWeight: AppWeight.medium,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
