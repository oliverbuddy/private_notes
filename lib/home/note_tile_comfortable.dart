import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../editor/block.dart';
import '../editor/markdown_view.dart';
import '../models/note.dart';
import '../theme/app_theme.dart';
import 'note_preview_cache.dart';
import '../ui/local_image.dart';
import '../ui/pressable.dart';
import '../ui/tile_more_button.dart';
import '../ui/note_table_preview.dart';
import '../ui/quote_block.dart';
import '../ui/tag_chip.dart';
import '../util/date_format.dart';
import '../util/text_highlight.dart';

/// 附件行：整行只有一个**本地**文件链接（`[文件名](路径)`）。
///
/// 正则与 `block.dart` 的 `_filePattern` 保持一致（行尾容忍空格 / `\r`，
/// 路径不含空白）—— 笔记文件可能被 Windows 编辑器或复制粘贴改动过，
/// 旧版就栽在「行尾多了个空格，附件不识别」上。
/// 行首允许带标题记号：老数据里出现过 `## [文件](assets/…)`（附件被插进
/// 标题行），详情页同样按附件渲染，摘要必须跟上。
final RegExp _attachmentLine =
    RegExp(r'^(?:#{1,6}[ \t]+)?\[([^\]]+)\]\(([^)\s]+)\)[ \t\r]*$');

/// 外链不是附件（http/https）。
bool _isLocalFileLink(String path) =>
    !path.startsWith('http://') && !path.startsWith('https://');

/// 引用行：捕获整段 `> ` 标记与正文，用来算嵌套层数（`> >` 为两层）。
///
/// 与 `markdown_view.dart` 的引用正则保持一致；摘要把正文交给 QuoteBlock
/// 画竖条，因此这里必须把标记全部剥掉，否则嵌套引用会多渲染出一根 ▍。
final RegExp _quoteLine = RegExp(r'^\s*((?:>[ \t]*)+)(.*)$');

/// 舒适密度的列表行。
///
/// 这一档的信息量是「扫读」用的：最多 5 行摘要 + 缩略图 + 时间/标签。
/// 摘要必须剥掉 markdown 记号，否则每一行都以 `# ` 或 `**` 开头，像在看源码。
class NoteTileComfortable extends StatelessWidget {
  const NoteTileComfortable({
    super.key,
    required this.note,
    required this.thumbnailPaths,
    this.hiddenThumbnailCount = 0,
    this.query = '',
    this.maxSummaryLines = 5,
    required this.onTap,
    required this.onLongPress,
    this.onMore,
  });

  final Note note;

  /// 最多 3 个绝对路径。
  final List<String> thumbnailPaths;

  /// 超过 3 张时，第三张上盖 `+N`。
  final int hiddenThumbnailCount;

  final String query;

  /// 浏览时 5 行，搜索时压到 2 行 —— 结果多时更需要一屏看到更多条目。
  final int maxSummaryLines;

  final VoidCallback onTap;
  final VoidCallback onLongPress;

  /// 卡片右下角「⋯」的回调；为 null 时不显示按钮（测试里的纯展示用法）。
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    // 正文解析走缓存：同一篇笔记在列表通知 / 滚回视口时不再重复切段。
    // 锁定笔记：正文不在内存里，列表只显示明文标题与标签，不渲染摘要。
    final NotePreviewData preview =
        note.locked ? NotePreviewData.empty() : notePreviewCache.of(note);
    // 正文按「文字段 / 表格段」切开后顺序渲染：有几张表格就画几张，
    // 不会出现「第一张表格之后、第二张表格被跳过」的错乱。
    final List<NotePreviewSegment> segments = preview.segments;
    // 搜索高亮退回纯文本摘要（表格不参与关键字高亮）；浏览态不计算。
    final String plainText = note.locked || query.isEmpty
        ? ''
        : preview.plainText;

    // 与详情页同一口径：字号 16、行高 1.6、字距 0.3（见详情页
    // `_buildStylesheet` 的正文规则）。以前这里用 1.5 / 0，同一篇笔记在
    // 列表里更紧、点进去更松，来回切换会觉得"字变了"。
    final summaryStyle = TextStyle(
      fontSize: AppFontSize.body,
      height: 1.6,
      letterSpacing: 0.3,
      leadingDistribution: TextLeadingDistribution.even,
      color: colors.text,
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 0),
      // 外层间距由列表负责（含卡间 12），这里只做卡片本体。
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: colors.page,
          // 卡片浮在 pageAlt 上：阴影负责与底色分层，0.5dp 发丝线
          // 负责在深色下把「亮一档的卡」边界收干净；两者缺一，
          // 深色下卡片就糊进页面底。曲线与提示卡、备份页主卡同源。
          shape: AppShape.outlined(AppRadius.card, colors.hairline),
          shadows: AppShadow.card,
        ),
        child: ClipPath(
          clipper: ShapeBorderClipper(
            shape: AppShape.continuous(AppRadius.card),
          ),
          child: AppPressable(
            onTap: onTap,
            onLongPress: onLongPress,
            // 卡片不缩放，整块轻微压暗/提亮（鸿蒙卡片的按压手感）；
            // 用蒙层而不是整体降透明度：正文和缩略图不会跟着闪。
            pressedScale: 1,
            pressedOpacity: 1,
            pressedColor: AppPress.overlay(context),
            child: Padding(
              // 窄屏卡片内边距收一档（16→14）：正文多出 4dp，
              // 320dp 机型一行能少折一次；常规宽度保持 16。
              padding: EdgeInsets.fromLTRB(
                MediaQuery.sizeOf(context).width < 360 ? 14 : AppSpace.lg,
                14,
                MediaQuery.sizeOf(context).width < 360 ? 14 : AppSpace.lg,
                14,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (note.locked)
                    Row(
                      children: <Widget>[
                        Icon(Icons.lock_outline_rounded,
                            size: AppIcon.badge, color: colors.tertiary),
                        const SizedBox(width: 6),
                        // 锁定笔记只露明文标题（锁定瞬间从首行生成），
                        // 正文与缩略图都不显示；旧数据没有标题时回落到「已锁定」。
                        Expanded(
                          child: Text.rich(
                            TextSpan(
                              children: highlightSpans(
                                text: note.title.isEmpty ? '已锁定' : note.title,
                                query: query,
                                style: TextStyle(
                                  fontSize: AppFontSize.labelLg,
                                  height: 1.4,
                                  color: colors.tertiary,
                                ),
                                highlightColor: colors.searchHit,
                              ),
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    )
                  else ...<Widget>[
                    if (query.isEmpty) ...<Widget>[
                      // 整卡预览严格限制在 maxSummaryLines 行以内：表格的
                      // 每一行和正文的每一行共用同一份预算，用完即止。
                      LayoutBuilder(
                        builder: (BuildContext context, BoxConstraints c) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: _previewWidgets(
                              context,
                              segments,
                              summaryStyle,
                              colors,
                              c.maxWidth,
                              preview,
                            ),
                          );
                        },
                      ),
                      if (segments.isEmpty && thumbnailPaths.isEmpty)
                        // 只有图片的笔记不再写「（无正文）」：下面直接就是
                        // 图片行，多一行提示会让它看起来像空笔记。
                        Text(
                          '（无正文）',
                          style: summaryStyle.copyWith(color: colors.tertiary),
                        ),
                    ] else
                      Text.rich(
                        TextSpan(
                          children: highlightSpans(
                            // 命中可能在很后面：从命中那一行取摘要，卡片上
                            // 才看得见高亮，而不是永远只露开头两行。
                            text: searchSnippet(plainText, query),
                            query: query,
                            style: summaryStyle,
                            highlightColor: colors.searchHit,
                          ),
                        ),
                        maxLines: maxSummaryLines,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                  if (thumbnailPaths.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 10),
                    Row(
                      children: <Widget>[
                        for (var i = 0; i < thumbnailPaths.length; i++)
                          Padding(
                            padding: EdgeInsets.only(
                              right: i == thumbnailPaths.length - 1 ? 0 : 6,
                            ),
                            child: _Thumbnail(
                              path: thumbnailPaths[i],
                              // 只有一张图时放大到 88：仍属「小图」，但单独一张
                              // 56 的方块放在整行里会显得空。多图仍走 56 方格，
                              // 三张刚好排满一行。
                              size: thumbnailPaths.length == 1 ? 88 : 56,
                              overlayCount: (i == thumbnailPaths.length - 1 &&
                                      hiddenThumbnailCount > 0)
                                  ? hiddenThumbnailCount
                                  : 0,
                            ),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  _MetaRow(note: note, onMore: onMore),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 按正文顺序渲染预览，整卡共用 [maxSummaryLines] 行预算。
  ///
  /// 表格的每一行和正文的每一行都从同一份预算里扣，用完即止。之前每张
  /// 表格各自占满 5 行，两张表格就撑到 10 行（用户反馈「显示内容太多」）。
  List<Widget> _previewWidgets(
    BuildContext context,
    List<NotePreviewSegment> segments,
    TextStyle style,
    AppColors colors,
    double maxWidth,
    NotePreviewData preview,
  ) {
    final List<Widget> widgets = <Widget>[];
    var remaining = math.max(0, maxSummaryLines);
    for (var index = 0; index < segments.length; index++) {
      final NotePreviewSegment segment = segments[index];
      if (remaining <= 0) {
        break;
      }
      final List<List<String>>? rows = segment.rows;
      Widget? widget;
      if (rows != null) {
        if (rows.isEmpty) {
          continue;
        }
        final List<List<String>> shown = rows.length <= remaining
            ? rows
            : rows.take(remaining).toList(growable: false);
        remaining -= shown.length;
        widget = NoteTablePreview(rows: shown);
      } else {
        final String text = excerptSource(segment.text ?? '', maxLines: remaining);
        final int lines = _measurePreviewLines(
          context,
          text,
          style,
          maxWidth,
          remaining,
          preview,
          index,
        );
        if (lines <= 0) {
          continue;
        }
        remaining -= lines;
        widget = _SummaryMarkdown(
          source: text,
          style: style,
          colors: colors,
          // 1.0 = 与详情页同一套标题层级。以前压到 0.86，卡片里的 H1/H2
          // 比详情小一档，标题的视觉重量也对不上。
          headingBoost: 1,
          maxLines: lines,
          lineCache: preview,
          cachePrefix: 'seg$index',
        );
      }
      if (widgets.isNotEmpty) {
        // 卡片内部的块间距用 6（与详情页列表项间距同档）。摘要卡片是
        // 预览，不能照搬阅读页的 12：一段正文 + 一张表 + 一张图各自再加
        // 12，卡片会显得稀稀拉拉。
        widgets.add(const SizedBox(height: 6));
      }
      widgets.add(widget);
    }
    return widgets;
  }

  /// 估算一段摘要文本在 [maxWidth] 下占多少视觉行（不超过 [cap]）。
  ///
  /// 直接用原始 markdown 文本测量：`#`、`**` 只会让估算偏多，宁可少显示
  /// 一行，也不能让卡片超过 [maxSummaryLines]。
  int _measurePreviewLines(
    BuildContext context,
    String text,
    TextStyle style,
    double maxWidth,
    int cap,
    NotePreviewData cache,
    int segmentIndex,
  ) {
    final List<String> lines = text.split('\n');
    while (lines.isNotEmpty && lines.last.trim().isEmpty) {
      lines.removeLast();
    }
    if (lines.isEmpty) {
      return 0;
    }
    if (maxWidth <= 0) {
      return math.min(lines.length, cap);
    }
    final TextDirection direction = Directionality.of(context);
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    final String cacheKey = '$segmentIndex|${maxWidth.round()}|$cap'
        '|${scaler.scale(1).toStringAsFixed(2)}|${direction.index}';
    final int? cached = cache.lineCountOf(cacheKey);
    if (cached != null) {
      return cached;
    }
    final TextPainter painter = TextPainter(
      text: TextSpan(text: lines.join('\n'), style: style),
      textDirection: direction,
      textScaler: scaler,
      maxLines: cap,
    )..layout(maxWidth: maxWidth);
    final int measured = painter.computeLineMetrics().length;
    painter.dispose();
    final int result = math.max(1, math.min(measured, cap));
    cache.rememberLineCount(cacheKey, result);
    return result;
  }
}

/// 摘要的块级渲染：引用按「整块浅底 + 左竖条」渲染，和详情页一致。
///
/// 普通行仍交给 [markdownSpans]（标题/列表/标签/加粗都在里面），
/// 只有遇到 `>` 行时切成独立的引用块。摘要最多 5~6 行，按块分开
/// 不会带来明显的布局成本，但视觉上和详情页对得上了。
class _SummaryMarkdown extends StatelessWidget {
  const _SummaryMarkdown({
    required this.source,
    required this.style,
    required this.colors,
    required this.headingBoost,
    required this.maxLines,
    this.lineCache,
    this.cachePrefix = '',
  });

  final String source;
  final TextStyle style;
  final AppColors colors;
  final double headingBoost;
  final int maxLines;

  /// 行数测量缓存；由列表卡片传入，避免每次 build 重复跑 TextPainter。
  final NotePreviewData? lineCache;

  /// 同一张卡片内多个摘要块的命名空间（段下标）。
  final String cachePrefix;

  @override
  Widget build(BuildContext context) {
    if (source.isEmpty) {
      return const SizedBox.shrink();
    }
    final List<_SummaryBlock> blocks = _split(source);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 跨块统计「实际视觉行数」：以前每个块各自 maxLines，长行折行后
        // 总量会远超上限（用户看到 8 行）。这里用 TextPainter 量出每块
        // 真实占几行，留给后面的块，最后一块用剩余行数省略号收尾。
        final TextScaler textScaler = MediaQuery.textScalerOf(context);
        int remaining = math.max(1, maxLines);
        final List<Widget> children = <Widget>[];
        // 连续空行合并成一个 6dp 缝隙。
        //
        // 摘要卡片不是正文：一个空行按整行高（16×1.6=25.6）撑开，再叠加
        // 块间距，5 行预算会被空行吃掉一大半，用户看到的就是「字少、
        // 间距巨大」。折叠后段落之间只留 6dp，卡片节奏和正文段落一致
        // 但更紧凑（卡片是预览，不是阅读页）。
        bool pendingBlank = false;
        for (final _SummaryBlock block in blocks) {
          if (remaining <= 0) {
            break;
          }
          if (block.isBlank) {
            if (children.isNotEmpty) {
              pendingBlank = true;
            }
            continue;
          }
          if (pendingBlank) {
            children.add(const SizedBox(height: 6));
            pendingBlank = false;
            remaining -= 1;
          }
          if (block.attachmentName != null) {
            children.add(_buildAttachment(block.attachmentName!));
            remaining -= 1;
            continue;
          }
          if (block.isCode) {
            // 代码块交给阅读态组件渲染成整宽圆角卡片，与详情页一致。
            children.add(
              MarkdownBlockView(
                text: block.text,
                baseSize: style.fontSize ?? 16,
              ),
            );
            remaining -= math.max(1, block.text.split('\n').length);
            continue;
          }
          if (block.isQuote) {
            children.add(
              _buildQuote(block.text, remaining, block.quoteDepth),
            );
            remaining -= _measureLines(
              context,
              block.text,
              style.copyWith(
                fontSize: AppQuote.fontSize,
                height: AppQuote.height,
                letterSpacing: AppQuote.letterSpacing,
                leadingDistribution: TextLeadingDistribution.even,
              ),
              constraints.maxWidth,
              remaining,
              textScaler,
            );
            continue;
          }
          final List<InlineSpan> spans = markdownSpans(
            block.text,
            style,
            colors,
            headingBoost: headingBoost,
          );
          children.add(
            Text.rich(
              TextSpan(children: spans),
              maxLines: remaining,
              overflow: TextOverflow.ellipsis,
            ),
          );
          remaining -= _measureLines(
            context,
            block.text,
            style,
            constraints.maxWidth,
            remaining,
            textScaler,
            headingBoost: headingBoost,
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: children,
        );
      },
    );
  }

  /// 量出这一块在 [maxWidth] 下占多少视觉行（不超过 [cap]）。
  int _measureLines(
    BuildContext context,
    String text,
    TextStyle textStyle,
    double maxWidth,
    int cap,
    TextScaler textScaler, {
    double headingBoost = 0,
  }) {
    if (maxWidth <= 0) {
      return 1;
    }
    final TextDirection direction = Directionality.of(context);
    final String cacheKey = '$cachePrefix|${text.length}|${text.hashCode}'
        '|${headingBoost.toStringAsFixed(2)}|${maxWidth.round()}|$cap'
        '|${textScaler.scale(1).toStringAsFixed(2)}|${direction.index}';
    final int? cached = lineCache?.lineCountOf(cacheKey);
    if (cached != null) {
      return cached;
    }
    final List<InlineSpan> spans = markdownSpans(
      text,
      textStyle,
      colors,
      headingBoost: headingBoost,
    ).map(_measurableSpan).toList(growable: false);
    final TextPainter painter = TextPainter(
      text: TextSpan(children: spans),
      textDirection: direction,
      textScaler: textScaler,
      maxLines: cap,
    )..layout(maxWidth: maxWidth);
    final int lines = painter.computeLineMetrics().length;
    painter.dispose();
    final int result = math.max(1, lines);
    lineCache?.rememberLineCount(cacheKey, result);
    return result;
  }

  /// 测量专用：把 [WidgetSpan]（标签胶囊、待办勾选框）换成文本占位。
  ///
  /// `TextPainter` 不会为 `WidgetSpan` 计算占位尺寸，直接 layout 会抛
  /// 「dimensions != null」异常 —— release 下整张卡片会变成灰色错误块，
  /// 且错误块高度无穷大。这些小组件高度与一个空格相近，用于估算行数足够。
  InlineSpan _measurableSpan(InlineSpan span) {
    if (span is PlaceholderSpan) {
      return const TextSpan(text: ' ');
    }
    if (span is TextSpan && span.children != null) {
      return TextSpan(
        text: span.text,
        style: span.style,
        children: span.children!.map(_measurableSpan).toList(growable: false),
      );
    }
    return span;
  }

  /// 附件行：与详情页的附件卡片同一套语言（浅底圆角 + 文件图标 + 文件名），
  /// 只是高度压缩到摘要尺度 —— 列表里不需要「点击查看」的副标题。
  Widget _buildAttachment(String name) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: ShapeDecoration(
        color: colors.surface2,
        // 与详情页附件卡、代码块卡同一条连续圆角 + 发丝描边。
        shape: AppShape.outlined(AppRadius.block, colors.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            Icons.insert_drive_file_rounded,
            size: AppIcon.inline,
            color: colors.accent,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppFontSize.labelLg,
                height: 1.2,
                fontWeight: AppWeight.medium,
                color: colors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 引用块：外壳与详情编辑器共用 [QuoteBlock]（连竖条圆角都一致）。
  ///
  /// [depth] 是嵌套层数：`> >` 在详情页画两根竖条，摘要也对齐同一层数。
  Widget _buildQuote(String text, int lineBudget, int depth) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: QuoteBlock(
        depth: depth,
        child: Text.rich(
          TextSpan(
            children: markdownSpans(
              text,
              style.copyWith(
                fontSize: AppQuote.fontSize,
                height: AppQuote.height,
                letterSpacing: AppQuote.letterSpacing,
                leadingDistribution: TextLeadingDistribution.even,
                color: colors.text.withValues(alpha: 0.8),
              ),
              colors,
            ),
          ),
          maxLines: lineBudget,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }

  /// 把行分成「普通行」「连续引用行」「代码块」三组，保持原始顺序。
  List<_SummaryBlock> _split(String text) {
    final List<_SummaryBlock> blocks = <_SummaryBlock>[];
    final List<String> lines = <String>[];
    final List<String> codeLines = <String>[];
    bool inQuote = false;
    int quoteDepth = 0;
    bool inCode = false;

    void flush() {
      if (lines.isEmpty) {
        return;
      }
      blocks.add(_SummaryBlock(
        text: lines.join('\n'),
        isQuote: inQuote,
        quoteDepth: inQuote ? quoteDepth : 0,
      ));
      lines.clear();
      quoteDepth = 0;
    }

    void flushCode() {
      if (codeLines.isEmpty) {
        return;
      }
      // excerptSource 可能把闭合围栏截掉：补一个，让阅读态能正确识别。
      if (!codeLines.last.trimLeft().startsWith('```')) {
        codeLines.add('```');
      }
      blocks.add(_SummaryBlock.code(codeLines.join('\n')));
      codeLines.clear();
      inCode = false;
    }

    for (final line in text.split('\n')) {
      final String trimmedLeft = line.trimLeft();
      // 代码块：围栏内原样收集，摘要里也渲染成整宽卡片（用户反馈列表
      // 里代码块完全没有效果 —— 之前围栏被 excerptSource 直接删掉了）。
      if (trimmedLeft.startsWith('```')) {
        if (!inCode) {
          flush();
          inQuote = false;
          inCode = true;
          codeLines.add(line);
        } else {
          codeLines.add(line);
          flushCode();
        }
        continue;
      }
      if (inCode) {
        // 摘要空间有限：代码最多留 3 行，避免占满整张卡片。
        if (codeLines.length < 4) {
          codeLines.add(_clipSummaryCodeLine(line));
        }
        continue;
      }
      // 空行是块边界，同时保留为一处可见空隙：它之前的引用到此结束，
      // 之后的正文不属于引用（用户强调摘要里不能把空白行吃掉）。
      if (trimmedLeft.isEmpty) {
        flush();
        inQuote = false;
        // 首行是空行时不产生空隙（excerptSource 已裁掉首尾空行，
        // 这里再防一手），其余每个空行都算一行空隙。
        if (blocks.isNotEmpty) {
          blocks.add(const _SummaryBlock.blank());
        }
        continue;
      }
      // 附件行：详情页渲染成文件卡片，摘要里也必须是文件条目，
      // 不能退化成一条蓝色下划线链接（用户反馈两处不一致）。
      final RegExpMatch? attachment = _attachmentLine.firstMatch(trimmedLeft);
      if (attachment != null && _isLocalFileLink(attachment.group(2)!)) {
        flush();
        inQuote = false;
        blocks.add(_SummaryBlock.attachment(attachment.group(1)!.trim()));
        continue;
      }
      // 只认有 `>` 的行。super_editor 的 markdown 解析器**不实现** CommonMark
      // 的 lazy continuation（实测 `> 甲` 的下一行 `乙` 会解析成独立段落），
      // 详情页也就把它们渲染成两块；摘要跟着只认 `>`，两边才一致。
      final RegExpMatch? quoteMatch = _quoteLine.firstMatch(line);
      final bool quote = quoteMatch != null;
      if (quote != inQuote) {
        flush();
        inQuote = quote;
      }
      if (quote) {
        // 所有 `>` 标记都由 QuoteBlock 的竖条表现：这里剥干净（含嵌套层），
        // 只把层数交给 QuoteBlock，避免正文里再出现行内 ▍ 和重复底色。
        final int depth =
            '>'.allMatches(quoteMatch.group(1)!).length.clamp(1, 6);
        if (depth > quoteDepth) {
          quoteDepth = depth;
        }
        lines.add(quoteMatch.group(2)!);
      } else {
        lines.add(line);
      }
    }
    flush();
    flushCode();
    return blocks;
  }
}

/// 摘要里单行代码最多保留的字符数。
///
/// 压缩过的 JSON、base64、导出的 SQL 之类常常是「一整行几千字符」，在
/// 宽 360 的卡片里会折成几十上百个视觉行，把整张卡片撑到几千像素高，
/// 列表看起来就像「滚不到底」（用户反馈）。摘要只做预览，截断安全。
const int _maxSummaryCodeLineChars = 60;

/// 截断摘要里的单行代码，避免超长行把卡片撑高。
String _clipSummaryCodeLine(String line) {
  if (line.length <= _maxSummaryCodeLineChars) {
    return line;
  }
  var end = _maxSummaryCodeLineChars;
  // 不要从代理对（emoji 等）中间切开，否则末尾会出现两个乱码字符。
  final int last = line.codeUnitAt(end - 1);
  if (last >= 0xD800 && last <= 0xDBFF) {
    end += 1;
  }
  return '${line.substring(0, end)}…';
}

class _SummaryBlock {
  const _SummaryBlock({
    required this.text,
    required this.isQuote,
    this.quoteDepth = 0,
  })  : attachmentName = null,
        isBlank = false,
        isCode = false;

  const _SummaryBlock.attachment(this.attachmentName)
      : text = '',
        isQuote = false,
        quoteDepth = 0,
        isBlank = false,
        isCode = false;

  /// 空行：渲染成一行空隙，保留用户有意留出的段落间隔。
  const _SummaryBlock.blank()
      : text = '',
        isQuote = false,
        quoteDepth = 0,
        attachmentName = null,
        isBlank = true,
        isCode = false;

  /// 代码块（含围栏）：交给阅读态组件渲染成整宽卡片。
  const _SummaryBlock.code(this.text)
      : isQuote = false,
        quoteDepth = 0,
        attachmentName = null,
        isBlank = false,
        isCode = true;

  final String text;
  final bool isQuote;

  /// 引用嵌套层数（非引用块为 0）：`> >` 为 2，对应两根竖条。
  final int quoteDepth;

  /// 附件行的文件名；非附件块为 null。
  final String? attachmentName;

  /// 是否是空行。
  final bool isBlank;

  /// 是否是代码块。
  final bool isCode;
}

class _Thumbnail extends StatelessWidget {
  const _Thumbnail({required this.path, this.size = 56, this.overlayCount = 0});

  final String path;
  final double size;
  final int overlayCount;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final double radius = size >= 80 ? AppRadius.block : AppRadius.thumb;
    // 56 / 88dp 缩略图按实际显示尺寸解码，避免整张原图常驻 ImageCache。
    final int decodeExtent = localImageDecodeExtent(context, size, max: 1024);
    final image = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Image.file(
        File(path),
        width: size,
        height: size,
        // 只限制宽度，保持解码后的原始宽高比；同时限制高度会压扁图片。
        cacheWidth: decodeExtent,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => Container(
          width: size,
          height: size,
          color: colors.surface2,
          alignment: Alignment.center,
          child: Icon(Icons.image_not_supported_outlined,
              size: AppIcon.chip, color: colors.tertiary),
        ),
      ),
    );

    if (overlayCount <= 0) {
      return image;
    }

    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          image,
          ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: Container(
              color: const Color(0xFF000000).withValues(alpha: 0.45),
              alignment: Alignment.center,
              child: Text(
                '+$overlayCount',
                style: const TextStyle(
                  fontSize: AppFontSize.caption,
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

class _MetaRow extends StatelessWidget {
  const _MetaRow({required this.note, this.onMore});

  final Note note;

  /// 卡片右下角的「⋯」；为 null 时不显示（高度保持原来的文字行高）。
  final VoidCallback? onMore;

  /// 卡片上最多展示的标签数：标签一多 Wrap 会折成好几行，把摘要挤出
  /// 卡片（用户实测）。多的收进「+N」，完整列表点进详情看。
  static const int _maxTags = 2;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final visibleTags = note.tags.take(_maxTags).toList();
    final overflow = note.tags.length - visibleTags.length;

    return Row(
      children: <Widget>[
        if (note.pinned)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: Icon(Icons.push_pin_rounded,
                size: AppIcon.badge, color: colors.accent),
          ),
        Text(
          formatListTime(note.updated),
          // 时间用 secondary：tertiary 在米底/深底上偏淡（12 号字对比不足），
          // 与紧凑档保持一致。medium 让 12 号时间在 11 号标签旁边不显得发虚。
          style: AppText.meta.copyWith(
            color: colors.secondary,
            fontWeight: AppWeight.medium,
          ),
        ),
        if (visibleTags.isNotEmpty) ...<Widget>[
          const SizedBox(width: 10),
          Expanded(
            child: Wrap(
              // 标签变小后间距也收一档：仍然一两个标签就收进一行，
              // 不再把摘要往下挤。
              spacing: 6,
              runSpacing: 4,
              children: <Widget>[
                for (final tag in visibleTags) TagChip(label: tag),
                if (overflow > 0)
                  TagChip(label: '+$overflow', isOverflow: true),
              ],
            ),
          ),
        ] else if (onMore != null)
          // 没有标签时把「⋯」推到行尾（有标签时 Expanded 已经占满）。
          const Spacer(),
        if (onMore != null) TileMoreButton(onTap: onMore!),
      ],
    );
  }
}
