import '../editor/block.dart';

final RegExp _unsafeNameChars = RegExp(r'[\\/:*?"<>|\x00-\x1F\x7F]');
final RegExp _fencedCode = RegExp(r'```[\s\S]*?```');

/// 第三方分享文件名主体：正文首个非空行 → 纯文本 → 非法字符清理 → 限长。
String shareFileBaseName(String body) {
  final String withoutCode = body.replaceAll(_fencedCode, ' ');
  // 竖线先按文件名非法字符处理，避免被 Markdown 表格解析成「 · 」。
  final String plain = plainSummary(withoutCode.replaceAll('|', ' '));
  final String firstLine = plain.split('\n').first.trim();
  final String cleaned = firstLine
      .replaceAll(_unsafeNameChars, ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (cleaned.isEmpty) {
    return '小记';
  }
  return cleaned.length > 60 ? cleaned.substring(0, 60) : cleaned;
}
