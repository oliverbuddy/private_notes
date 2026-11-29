import 'package:path/path.dart' as p;

/// 普通附件的大小上限：200 MB。
///
/// 与系统分享 / 「打开方式」导入通道共用同一个值，所有入口在这里统一判断，
/// 拷贝之前就拦下，不等到写满磁盘才失败。
const int maxAttachmentBytes = 200 * 1024 * 1024;

/// 视频的大小上限：2 GB。
///
/// 视频在应用内不解码（交给系统播放器），全程流式处理，放宽到 2 GB 不会
/// 有内存风险；再大的文件拷贝、备份的时间都过长，且大多数分享渠道本身
/// 也发不出去。
const int maxVideoBytes = 2 * 1024 * 1024 * 1024;

const Set<String> _videoExtensions = <String>{
  'mp4', 'mov', 'mkv', 'avi', 'webm', '3gp', '3g2', 'm4v', 'flv', 'wmv',
  'ts', 'mts', 'ogv',
};

/// 是否视频文件：按 MIME 或扩展名判断。
bool isVideoFile(String name, {String? mime}) {
  if (mime != null && mime.toLowerCase().startsWith('video/')) {
    return true;
  }
  return _videoExtensions.contains(p.extension(name).toLowerCase().replaceFirst('.', ''));
}

/// 这个文件适用的大小上限。
int attachmentLimitFor(String name, {String? mime}) =>
    isVideoFile(name, mime: mime) ? maxVideoBytes : maxAttachmentBytes;

/// 上限的展示文案：「200 MB」「2 GB」。
String attachmentLimitLabel(int limit) {
  const int gb = 1024 * 1024 * 1024;
  const int mb = 1024 * 1024;
  if (limit >= gb && limit % gb == 0) {
    return '${limit ~/ gb} GB';
  }
  return '${limit ~/ mb} MB';
}

/// 数据量的展示文案：B / KB / MB / GB。
///
/// `formatFileSize` 最大只到 MB，2 GB 的视频、几 GB 的备份会显示成
/// 「2048.0 MB」，不好读；这里补上 GB 一档。
String storageSizeLabel(int bytes) {
  const int gb = 1024 * 1024 * 1024;
  const int mb = 1024 * 1024;
  if (bytes >= gb) {
    return '${(bytes / gb).toStringAsFixed(1)} GB';
  }
  if (bytes >= mb) {
    return '${(bytes / mb).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) {
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }
  return '$bytes B';
}

/// 文件超过上限。
class AttachmentTooLargeException implements Exception {
  const AttachmentTooLargeException({required this.bytes, required this.limit});

  final int bytes;
  final int limit;

  /// 用户看得懂的一句话，[name] 是展示用的文件名。
  String message(String name) =>
      '「$name」超过 ${attachmentLimitLabel(limit)}，未导入';

  @override
  String toString() => message('文件');
}

/// 用户取消了导入（不算失败，不提示错误）。
class AttachmentImportCancelled implements Exception {
  const AttachmentImportCancelled();
}
