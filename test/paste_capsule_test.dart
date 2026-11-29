import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/data/note_repository.dart';
import 'package:xiaoji/data/note_store.dart';
import 'package:xiaoji/editor/lab/new_editor_page.dart';
import 'package:xiaoji/models/note.dart';
import 'package:xiaoji/theme/app_theme.dart';

/// 剪贴板读取行为：只在用户主动粘贴时真正读取，其余时候只探测。
void main() {
  const MethodChannel clipboardChannel = MethodChannel('xiaoji/clipboard');

  /// 记录「真正读取」的次数：Clipboard.getData 与 getHtml 各算一次。
  late int reads;
  late int peeks;
  late Map<Object?, Object?>? peekResult;
  late String clipboardText;

  setUp(() {
    reads = 0;
    peeks = 0;
    peekResult = <Object?, Object?>{'hasClip': true, 'hasText': true, 'stamp': 1000};
    clipboardText = '# 粘贴进来的标题';
  });

  void mockChannels(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'Clipboard.getData') {
          reads++;
          return <String, Object?>{'text': clipboardText};
        }
        if (call.method == 'Clipboard.hasStrings') {
          return <String, Object?>{'value': true};
        }
        return null;
      },
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      clipboardChannel,
      (MethodCall call) async {
        if (call.method == 'getHtml') {
          reads++;
          return null;
        }
        if (call.method == 'peekClipboard') {
          peeks++;
          return peekResult;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(clipboardChannel, null);
    });
  }

  Future<NoteRepository> createRepository(WidgetTester tester) async {
    final Directory tempDir = Directory.systemTemp.createTempSync('xiaoji_paste_');
    addTearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });
    late NoteRepository repository;
    await tester.runAsync(() async {
      final NoteStore store =
          await NoteStore.openAt(Directory('${tempDir.path}/Xiaoji'));
      repository = NoteRepository(store);
      await repository.load();
    });
    return repository;
  }

  Future<void> pumpFrames(WidgetTester tester, {int frames = 10}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Widget buildEditor(
    WidgetTester tester,
    NoteRepository repository, {
    double ime = 300,
  }) {
    final MediaQueryData base = MediaQueryData.fromView(tester.view);
    return MaterialApp(
      theme: AppTheme.light(),
      home: MediaQuery(
        data: base.copyWith(viewInsets: EdgeInsets.only(bottom: ime)),
        child: NewEditorPage(
          repository: repository,
          note: Note(
            id: 'paste_capsule',
            created: DateTime(2026, 11, 29, 10),
            updated: DateTime(2026, 11, 29, 10),
            body: '正文一行',
          ),
          autoFocus: true,
        ),
      ),
    );
  }

  Finder capsule() => find.byKey(const ValueKey<String>('paste-capsule'));

  /// 胶囊当前是否可见（透明度为 1）。
  double capsuleOpacity(WidgetTester tester) {
    final AnimatedOpacity opacity = tester.widget<AnimatedOpacity>(
      find
          .ancestor(of: capsule(), matching: find.byType(AnimatedOpacity))
          .first,
    );
    return opacity.opacity;
  }

  testWidgets('打开笔记、键盘弹出、回前台：只探测，不读取剪贴板', (WidgetTester tester) async {
    final NoteRepository repository = await createRepository(tester);
    mockChannels(tester);

    await tester.pumpWidget(buildEditor(tester, repository));
    await pumpFrames(tester);

    expect(peeks, greaterThan(0), reason: '应该通过探测知道剪贴板有内容');
    expect(reads, 0, reason: '打开笔记、键盘弹出时读取剪贴板会弹系统提示');

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpFrames(tester);
    expect(reads, 0, reason: '回前台同样只能探测');
  });

  testWidgets('剪贴板有新内容且键盘弹出时显示「粘贴」胶囊', (WidgetTester tester) async {
    final NoteRepository repository = await createRepository(tester);
    mockChannels(tester);

    await tester.pumpWidget(buildEditor(tester, repository));
    await pumpFrames(tester);

    expect(capsule(), findsOneWidget);
    expect(capsuleOpacity(tester), 1);
    expect(find.text('粘贴'), findsOneWidget);
  });

  testWidgets('点胶囊即粘贴：内容进入正文，同一段内容不再提示', (WidgetTester tester) async {
    final NoteRepository repository = await createRepository(tester);
    mockChannels(tester);

    await tester.pumpWidget(buildEditor(tester, repository));
    await pumpFrames(tester);
    expect(capsuleOpacity(tester), 1);
    expect(reads, 0);

    await tester.tap(capsule());
    await pumpFrames(tester);

    expect(reads, greaterThan(0), reason: '用户主动粘贴时才真正读取');
    expect(find.textContaining('粘贴进来的标题', findRichText: true), findsWidgets);
    expect(
      capsuleOpacity(tester),
      0,
      reason: '粘贴过的内容不再提示，避免再点一次插两遍',
    );

    // 粘贴后的行内标记补扫与保存防抖还挂着计时器：收尾时一起清掉。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('键盘收起后胶囊不显示', (WidgetTester tester) async {
    final NoteRepository repository = await createRepository(tester);
    mockChannels(tester);

    await tester.pumpWidget(buildEditor(tester, repository, ime: 0));
    await pumpFrames(tester);

    expect(capsuleOpacity(tester), 0);
  });

  testWidgets('剪贴板没有内容时不显示胶囊', (WidgetTester tester) async {
    final NoteRepository repository = await createRepository(tester);
    mockChannels(tester);
    peekResult = <Object?, Object?>{'hasClip': false};

    await tester.pumpWidget(buildEditor(tester, repository));
    await pumpFrames(tester, frames: 14);

    expect(peeks, greaterThan(0));
    expect(capsuleOpacity(tester), 0);
    expect(reads, 0);
  });

  testWidgets('探测通道不可用时静默处理：不显示胶囊也不报错', (WidgetTester tester) async {
    final NoteRepository repository = await createRepository(tester);
    mockChannels(tester);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      clipboardChannel,
      (MethodCall call) async {
        if (call.method == 'peekClipboard') {
          throw PlatformException(code: 'unavailable');
        }
        return null;
      },
    );

    await tester.pumpWidget(buildEditor(tester, repository));
    await pumpFrames(tester, frames: 14);

    expect(capsuleOpacity(tester), 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('粘贴后剪贴板换了新内容，胶囊重新出现', (WidgetTester tester) async {
    final NoteRepository repository = await createRepository(tester);
    mockChannels(tester);

    await tester.pumpWidget(buildEditor(tester, repository));
    await pumpFrames(tester);

    await tester.tap(capsule());
    await pumpFrames(tester);
    expect(capsuleOpacity(tester), 0, reason: '刚粘贴过，先收起');

    // 用户切出去复制了别的内容再回来：复制时间变了。
    peekResult = <Object?, Object?>{'hasClip': true, 'hasText': true, 'stamp': 2000};
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpFrames(tester);

    expect(capsuleOpacity(tester), 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });
}
