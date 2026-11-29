import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../platform/platform_features.dart';

const MethodChannel _channel = MethodChannel('xiaoji/native');

/// 文件名里不允许出现、或换个系统就出问题的字符。
final RegExp _unsafeNameChars = RegExp(r'[\\/:*?"<>|\x00-\x1F\x7F]');

/// 由笔记标题生成 `.md` 文件名：去掉路径分隔符与控制字符，限长，保证以
/// `.md` 结尾；标题为空时用「小记.md」。
///
/// 文件名会原样显示在接收方（微信聊天里看到的就是它），所以要可读。
String markdownFileName(String title) {
  final String cleaned = title
      .replaceAll(_unsafeNameChars, ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  const int maxLength = 60;
  final String base = cleaned.isEmpty
      ? '小记'
      : cleaned.length > maxLength
          ? cleaned.substring(0, maxLength)
          : cleaned;
  return '$base.md';
}

/// 把笔记正文写成缓存里的 `.md` 文件，返回文件路径。
///
/// 内容就是 [body] 原样写入，不做任何加工。同名文件直接覆盖：同一个标题
/// 分享两次不该留下两份。
Future<File> writeMarkdownShareFile({
  required String body,
  required String title,
  required Directory directory,
}) async {
  final File file = File(p.join(directory.path, markdownFileName(title)));
  await file.writeAsString(body, flush: true);
  await _cleanupOldShareMarkdown(directory);
  return file;
}

/// 把笔记正文作为 `.md` 文件交给系统分享面板（微信、文件管理等）。
///
/// 文件内容就是正文的原始 Markdown 源码：不带 frontmatter、不加落款、
/// 不弹提示。正文里指向本地附件的相对路径保持原样，图片和附件不会随
/// 文件一起发送。
///
/// 返回 false 表示当前平台没有这条能力（测试、桌面）。失败时抛
/// [PlatformException]，调用方负责提示。
Future<bool> shareNoteAsMarkdown({
  required String body,
  required String title,
}) async {
  if (!PlatformFeatures.isAndroid) {
    return false;
  }
  final File file = await writeMarkdownShareFile(
    body: body,
    title: title,
    directory: await getTemporaryDirectory(),
  );
  await _channel.invokeMethod<void>('shareFile', <String, Object?>{
    'path': file.path,
    'title': '分享 Markdown',
  });
  return true;
}

/// 删除一天前留在缓存根目录的分享用 `.md`（只由本功能写入）。
Future<void> _cleanupOldShareMarkdown(Directory directory) async {
  try {
    final DateTime deadline = DateTime.now().subtract(const Duration(days: 1));
    await for (final FileSystemEntity entity in directory.list()) {
      if (entity is! File || !entity.path.endsWith('.md')) {
        continue;
      }
      try {
        if ((await entity.lastModified()).isBefore(deadline)) {
          await entity.delete();
        }
      } catch (_) {
        // 单个文件删不掉不影响其它清理。
      }
    }
  } catch (_) {
    // 缓存目录读取失败不影响分享。
  }
}
