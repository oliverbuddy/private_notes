import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../platform/platform_features.dart';

const MethodChannel _channel = MethodChannel('xiaoji/native');

/// 用系统 / 第三方查看器打开附件（PDF、Office、文本、压缩包等）。
///
/// 返回 true 表示已经交给外部应用打开；false 表示当前平台没有这条能力
/// （测试、桌面），由调用方决定要不要提示。
///
/// 为什么先拷到缓存目录：附件存在应用私有目录 `assets/` 下，`FileProvider`
/// 只注册了缓存目录（`share_paths.xml`，与分享长图同一条链路）。复制一份
/// 再换成 `content://` 授权 URI，既不用放宽 provider 的暴露范围，也不用
/// 申请任何存储权限。
///
/// 失败时抛 [PlatformException]（如 `no_viewer` = 设备上没有能打开该格式的
/// 应用），调用方负责提示。
Future<bool> openAttachmentWithSystemViewer(String sourcePath) async {
  if (!PlatformFeatures.isAndroid) {
    return false;
  }
  final File target = await _copyToCache(sourcePath);
  await _channel.invokeMethod<void>('openFile', <String, Object?>{
    'path': target.path,
  });
  return true;
}

/// 用系统分享面板把附件发出去（ACTION_SEND）。
///
/// 没有能预览该格式的应用时的兜底：用户可以把文件发到微信/WPS 等能看的
/// 地方，而不是只能看到一句「打不开」。返回 false 表示当前平台没有这条
/// 能力；失败时抛 [PlatformException]。
Future<bool> shareAttachmentWithSystem(String sourcePath, {String? title}) async {
  if (!PlatformFeatures.isAndroid) {
    return false;
  }
  final File target = await _copyToCache(sourcePath);
  await _channel.invokeMethod<void>('shareFile', <String, Object?>{
    'path': target.path,
    if (title != null) 'title': title,
  });
  return true;
}

/// 附件在应用私有目录里，外部应用拿不到：先复制一份到缓存目录，再换成
/// `content://` 授权 URI（FileProvider 只注册了 cache-path，见
/// `share_paths.xml`），既不放宽暴露范围，也不用申请存储权限。
///
/// 附件可能很大（视频到 2 GB），所以：
///  - 已经在缓存目录里的文件不再拷贝；
///  - 缓存里已有同一份文件的副本时直接复用，不重复拷一遍。
///
/// 「同一份」不能只看文件名和大小：附件都叫 `1.jpg`、`2.pdf`，不同笔记里的
/// 同名文件如果挤在一个目录里，「同样大小就复用」会把别的笔记的文件打开 /
/// 发出去。所以副本按附件所在目录（笔记 id）分开存，并且源文件在副本生成
/// 之后改过就重新拷贝。
Future<File> _copyToCache(String sourcePath) async {
  final File source = File(sourcePath);
  if (!await source.exists()) {
    throw PlatformException(code: 'missing_file', message: '文件不存在');
  }
  final Directory temp = await getTemporaryDirectory();
  if (p.isWithin(temp.path, source.path)) {
    return source;
  }
  final Directory root = Directory(p.join(temp.path, 'open'));
  final Directory directory = Directory(p.join(root.path, _cacheOwnerOf(source.path)));
  await directory.create(recursive: true);
  final File target = File(p.join(directory.path, p.basename(sourcePath)));
  final int length = await source.length();
  if (await target.exists() &&
      await target.length() == length &&
      !(await source.lastModified()).isAfter(await target.lastModified())) {
    return target;
  }
  // 先写临时文件再改名：拷贝中途被打断，不会留下半个「看起来完整」的副本。
  final File tmp = File('${target.path}.tmp');
  try {
    await source.copy(tmp.path);
    await tmp.rename(target.path);
  } catch (_) {
    try {
      if (await tmp.exists()) {
        await tmp.delete();
      }
    } catch (_) {
      // 临时文件删不掉由下面的定期清理兜底。
    }
    rethrow;
  }
  // 一个视频就是 2 GB，缓存里只留最近一天打开过的。
  await _cleanupOldOpenCopies(root, keep: target);
  return target;
}

/// 缓存副本所在的子目录名：附件所在目录的名字（即笔记 id），只保留安全字符。
String _cacheOwnerOf(String path) {
  final String name = p.basename(p.dirname(path));
  final String safe = name.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  return safe.isEmpty ? '_' : safe;
}

/// 删除 `open/` 目录里一天前的副本与残留的 `.tmp`（[keep] 是刚用的那份）。
Future<void> _cleanupOldOpenCopies(Directory root, {required File keep}) async {
  try {
    final DateTime deadline = DateTime.now().subtract(const Duration(days: 1));
    await for (final FileSystemEntity entity
        in root.list(recursive: true, followLinks: false)) {
      if (entity.path == keep.path) {
        continue;
      }
      try {
        // stat() 对文件和目录都适用（lastModified() 只有 File 有）。
        if ((await entity.stat()).modified.isBefore(deadline)) {
          // 目录非空时删除会失败（里面还有在用的副本），忽略即可。
          await entity.delete();
        }
      } catch (_) {
        // 单个文件删不掉不影响其它清理。
      }
    }
  } catch (_) {
    // 目录读取失败不影响打开附件。
  }
}
