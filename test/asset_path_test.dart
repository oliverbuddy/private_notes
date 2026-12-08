import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xiaoji/data/note_store.dart';

/// 资源路径越界防护：正文可以来自导入的第三方 Markdown，
/// `../` 或任意绝对路径不能让它读到数据目录之外的文件。
void main() {
  late Directory tempDir;
  late NoteStore store;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('xiaoji_asset_path_');
    store = await NoteStore.openAt(tempDir);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('resolveAssetPath', () {
    test('应用自己的相对路径解析到数据目录内', () {
      final String? path = store.resolveAssetPath('assets/n1/1.jpg');
      expect(path, isNotNull);
      expect(path, store.absoluteAssetPath('assets/n1/1.jpg'));
      expect(p.isWithin(store.root.path, path!), isTrue);
    });

    test('../ 不能跳出数据目录', () {
      expect(store.resolveAssetPath('../../secret.txt'), isNull);
      expect(
        store.resolveAssetPath('assets/../../outside.jpg'),
        isNull,
        reason: '先合法再越界的组合也要拒绝',
      );
    });

    test('目录外的绝对路径被拒绝', () {
      expect(store.resolveAssetPath('/etc/passwd'), isNull);
      expect(
        store.resolveAssetPath(p.join(tempDir.parent.path, 'sibling.txt')),
        isNull,
      );
    });

    test('目录内的绝对路径仍然可用（兼容旧数据）', () {
      final String absolute = store.absoluteAssetPath('assets/n1/1.jpg');
      expect(store.resolveAssetPath(absolute), absolute);
    });

    test('数据目录本身不算资源文件', () {
      expect(store.resolveAssetPath('.'), isNull);
      expect(store.resolveAssetPath(store.root.path), isNull);
    });
  });
}
