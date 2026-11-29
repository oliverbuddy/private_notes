import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/util/attachment_viewer.dart';

/// 打开 / 分享附件前的缓存副本：复用规则不能把别的笔记的同名文件发出去。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const MethodChannel nativeChannel = MethodChannel('xiaoji/native');
  const MethodChannel pathProviderChannel =
      MethodChannel('plugins.flutter.io/path_provider');

  late Directory root;
  late Directory cache;
  late Directory noteA;
  late Directory noteB;

  /// 原生侧收到的 openFile / shareFile 调用。
  final List<MethodCall> calls = <MethodCall>[];

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    root = Directory.systemTemp.createTempSync('xiaoji_viewer_');
    cache = Directory('${root.path}/cache')..createSync();
    noteA = Directory('${root.path}/assets/note-a')..createSync(recursive: true);
    noteB = Directory('${root.path}/assets/note-b')..createSync(recursive: true);
    calls.clear();
    messenger.setMockMethodCallHandler(pathProviderChannel, (MethodCall call) async {
      return cache.path;
    });
    messenger.setMockMethodCallHandler(nativeChannel, (MethodCall call) async {
      calls.add(call);
      return true;
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(pathProviderChannel, null);
    messenger.setMockMethodCallHandler(nativeChannel, null);
    root.deleteSync(recursive: true);
  });

  List<File> copies() {
    final Directory open = Directory('${cache.path}/open');
    if (!open.existsSync()) {
      return const <File>[];
    }
    return open.listSync(recursive: true).whereType<File>().toList();
  }

  Future<void> open(String path) =>
      openAttachmentWithSystemViewer(path);

  test('不同笔记里的同名同大小附件：各打开各的内容，不串', () async {
    File('${noteA.path}/1.pdf').writeAsStringSync('AAAA');
    File('${noteB.path}/1.pdf').writeAsStringSync('BBBB');

    await open('${noteA.path}/1.pdf');
    await open('${noteB.path}/1.pdf');

    final List<String> opened = <String>[
      for (final MethodCall call in calls) call.arguments['path'] as String,
    ];
    expect(opened, hasLength(2));
    expect(opened[0], isNot(opened[1]), reason: '两篇笔记的副本不能是同一份');
    expect(File(opened[0]).readAsStringSync(), 'AAAA');
    expect(File(opened[1]).readAsStringSync(), 'BBBB');
    // 文件名保持原样：接收方（系统查看器 / 微信）看到的还是 1.pdf。
    for (final String path in opened) {
      expect(path.endsWith('/1.pdf'), isTrue);
    }
  });

  test('同一个附件再次打开：复用副本，不重复拷贝', () async {
    File('${noteA.path}/1.pdf').writeAsStringSync('AAAA');

    await open('${noteA.path}/1.pdf');
    final DateTime copiedAt = copies().single.lastModifiedSync();
    await open('${noteA.path}/1.pdf');

    final List<String> opened = <String>[
      for (final MethodCall call in calls) call.arguments['path'] as String,
    ];
    expect(opened[0], opened[1]);
    expect(copies(), hasLength(1));
    expect(copies().single.lastModifiedSync(), copiedAt);
  });

  test('源文件在副本生成后被改成同样大小的不同内容：重新拷贝', () async {
    final File source = File('${noteA.path}/1.pdf');
    source.writeAsStringSync('AAAA');
    await open(source.path);
    expect(File(copies().single.path).readAsStringSync(), 'AAAA');

    source.writeAsStringSync('ZZZZ');
    await source.setLastModified(DateTime.now().add(const Duration(minutes: 1)));
    await open(source.path);

    expect(File(copies().single.path).readAsStringSync(), 'ZZZZ');
  });

  test('源文件已经在缓存目录里：原样返回，不再拷贝', () async {
    final File source = File('${cache.path}/share/image.jpg');
    source.createSync(recursive: true);
    source.writeAsStringSync('image');

    await open(source.path);

    expect(calls.single.arguments['path'], source.path);
    expect(copies(), isEmpty);
  });

  test('文件不存在：抛 missing_file，不调用原生', () async {
    expect(
      open('${noteA.path}/none.pdf'),
      throwsA(
        isA<PlatformException>().having(
          (PlatformException error) => error.code,
          'code',
          'missing_file',
        ),
      ),
    );
    expect(calls, isEmpty);
  });

  test('一天前的旧副本被清理，最近的不动', () async {
    final Directory stale = Directory('${cache.path}/open/old-note')
      ..createSync(recursive: true);
    final File staleFile = File('${stale.path}/9.mp4');
    staleFile.writeAsStringSync('stale');
    await staleFile.setLastModified(DateTime.now().subtract(const Duration(days: 2)));
    final File staleTmp = File('${stale.path}/9.mp4.tmp');
    staleTmp.writeAsStringSync('half');
    await staleTmp.setLastModified(DateTime.now().subtract(const Duration(days: 2)));
    final Directory recent = Directory('${cache.path}/open/recent-note')
      ..createSync(recursive: true);
    final File recentFile = File('${recent.path}/2.pdf');
    recentFile.writeAsStringSync('recent');

    File('${noteA.path}/1.pdf').writeAsStringSync('AAAA');
    await open('${noteA.path}/1.pdf');

    expect(staleFile.existsSync(), isFalse);
    expect(staleTmp.existsSync(), isFalse, reason: '拷贝中途留下的半截文件也要清');
    expect(recentFile.existsSync(), isTrue);
    expect(recentFile.readAsStringSync(), 'recent');
    expect(File('${noteA.path}/1.pdf').existsSync(), isTrue, reason: '源附件永远不动');
  });

  test('分享附件：同一个缓存路径，标题原样交给原生', () async {
    File('${noteA.path}/1.pdf').writeAsStringSync('AAAA');

    final bool shared = await shareAttachmentWithSystem(
      '${noteA.path}/1.pdf',
      title: '分享笔记',
    );

    expect(shared, isTrue);
    expect(calls.single.method, 'shareFile');
    expect(calls.single.arguments['title'], '分享笔记');
    expect(File(calls.single.arguments['path'] as String).readAsStringSync(), 'AAAA');
  });
}
