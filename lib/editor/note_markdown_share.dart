import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../platform/platform_features.dart';
import '../util/share_file_name.dart';

const MethodChannel _channel = MethodChannel('xiaoji/native');

/// 由正文首个非空行生成 `.md` 文件名；空笔记用「小记.md」。
String markdownFileName(String body) => '${shareFileBaseName(body)}.md';

/// 把笔记正文写成缓存里的 `.md` 文件，返回文件路径。
///
/// 内容就是 [body] 原样写入，不做任何加工。同一首行分享两次覆盖同名文件。
Future<File> writeMarkdownShareFile({
  required String body,
  required Directory directory,
}) async {
  final File file = File(p.join(directory.path, markdownFileName(body)));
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
}) async {
  if (!PlatformFeatures.isAndroid) {
    return false;
  }
  final File file = await writeMarkdownShareFile(
    body: body,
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
