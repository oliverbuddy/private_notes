import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/data/note_store.dart';
import 'package:xiaoji/models/note.dart';

Future<NoteStore> _createStore() async {
  final Directory temp = Directory.systemTemp.createTempSync('xiaoji_ver_');
  addTearDown(() {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });
  return NoteStore.openAt(Directory('${temp.path}/Xiaoji'));
}

/// 模拟原生加解密：sealText 返回正文的 base64，openText 还原；
/// 非法 base64 视为解密失败。
void _mockCipherChannel() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel channel = MethodChannel('xiaoji/native');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (MethodCall call) async {
    if (call.method == 'sealText') {
      return base64Encode(utf8.encode(call.arguments['text'] as String));
    }
    if (call.method == 'openText') {
      final String payload = call.arguments['payload'] as String;
      try {
        return utf8.decode(base64Decode(payload));
      } catch (_) {
        throw PlatformException(code: 'open_failed');
      }
    }
    return null;
  });
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
}

String _enc(String text) => base64Encode(utf8.encode(text));

void main() {
  final DateTime base = DateTime(2026, 11, 8, 9, 0);

  test('首次保存不产生版本，改动后留上一版', () async {
    final NoteStore store = await _createStore();
    final Note first = Note(
      id: '20261108-0900-abcd',
      created: base,
      updated: base,
      body: '第一版',
    );
    await store.saveNote(first);
    expect(await store.listVersions(first.id), isEmpty);

    await store.saveNote(
      first.copyWith(updated: base.add(const Duration(minutes: 1)), body: '第二版'),
    );
    final List<NoteVersion> versions = await store.listVersions(first.id);
    expect(versions, hasLength(1));
    expect(await store.readVersion(versions.first), contains('第一版'));
  });

  test('正文没变不留版本', () async {
    final NoteStore store = await _createStore();
    final Note note = Note(
      id: 'n1',
      created: base,
      updated: base,
      body: '同样的正文',
    );
    await store.saveNote(note);
    await store.saveNote(note.copyWith(updated: base.add(const Duration(minutes: 1))));
    expect(await store.listVersions(note.id), isEmpty);
  });

  test('10 分钟内连续保存只留一版（节流）', () async {
    final NoteStore store = await _createStore();
    final Note note = Note(id: 'n2', created: base, updated: base, body: 'A');
    await store.saveNote(note);
    await store.saveNote(note.copyWith(body: 'B'));
    await store.saveNote(note.copyWith(body: 'C'));
    await store.saveNote(note.copyWith(body: 'D'));
    expect(await store.listVersions(note.id), hasLength(1));
  });

  test('恢复版本会先给当前内容留一版，正文回到旧版本', () async {
    final NoteStore store = await _createStore();
    final Note note = Note(id: 'n3', created: base, updated: base, body: 'A');
    await store.saveNote(note);
    await store.saveNote(note.copyWith(body: 'B'));
    final List<NoteVersion> versions = await store.listVersions(note.id);
    expect(versions, hasLength(1));

    final Note current = note.copyWith(body: 'B');
    final Note? restored = await store.restoreVersion(current, versions.first);
    expect(restored, isNotNull);
    expect(restored!.body, 'A');
    final String onDisk = await File(store.pathFor(current)).readAsString();
    expect(onDisk, contains('A'));

    // 恢复前的内容也留了一版，可再改回去。
    expect(await store.listVersions(note.id), hasLength(2));
  });

  test('锁定笔记的版本是密文，不含明文', () async {
    final NoteStore store = await _createStore();
    final Note locked = Note(
      id: 'n4',
      created: base,
      updated: base,
      locked: true,
      body: '${Note.lockEnvelopePrefix}AAA',
    );
    await store.saveNote(locked);
    await store.saveNote(
      locked.copyWith(body: '${Note.lockEnvelopePrefix}BBB'),
    );
    final NoteVersion version = (await store.listVersions(locked.id)).single;
    final String raw = await store.readVersion(version);
    expect(raw, contains('XIAOJI-LOCK-1:AAA'));
    expect(raw, isNot(contains('明文正文')));
  });

  test('删除时历史版本跟着进回收站，恢复后回来', () async {
    final NoteStore store = await _createStore();
    final Note note = Note(id: 'n5', created: base, updated: base, body: 'A');
    await store.saveNote(note);
    await store.saveNote(note.copyWith(body: 'B'));
    await store.deleteNote(note.copyWith(body: 'B'));
    expect(
      await Directory(store.versionDirectoryOf(note.id).path).exists(),
      isFalse,
      reason: '版本目录应随笔记一起进回收站，不能留在 versions/ 里',
    );

    final TrashedNote trashed = (await store.listTrash()).single;
    await store.restoreFromTrash(trashed);
    expect(await store.listVersions(note.id), isNotEmpty);
  });

  test('版本超过保留上限时自动清理', () async {
    final NoteStore store = await _createStore();
    final Note note = Note(id: 'n6', created: base, updated: base, body: 'v0');
    await store.saveNote(note);

    // 手工造 25 个同一天的合法版本文件。
    final Directory dir = store.versionDirectoryOf(note.id);
    await dir.create(recursive: true);
    for (var i = 0; i < 25; i++) {
      final String stamp =
          '2026110${i % 8}-10${(i % 60).toString().padLeft(2, '0')}0${i % 10}-${i.toString().padLeft(3, '0')}';
      await File('${dir.path}/$stamp.md').writeAsString('v$i');
    }
    // 触发一次快照（正文变化）→ 顺带执行保留策略。
    await store.saveNote(note.copyWith(body: 'v-new'));
    final List<NoteVersion> versions = await store.listVersions(note.id);
    expect(versions.length, lessThanOrEqualTo(21));
    expect(versions, isNotEmpty);
  });

  test('锁定后历史版本转成密文、解锁后转回明文（闭环）', () async {
    _mockCipherChannel();
    final NoteStore store = await _createStore();
    final Note plain = Note(
      id: 'n7',
      created: base,
      updated: base,
      body: '第一版',
    );
    await store.saveNote(plain);
    await store.saveNote(plain.copyWith(body: '第二版'));
    expect(await store.listVersions(plain.id), hasLength(1));

    // 锁定：明文 → 密文。已有版本必须一起加密，且保留历史。
    await store.saveNote(plain.copyWith(
      locked: true,
      title: '第二版',
      body: '第二版',
    ));
    final List<NoteVersion> lockedVersions = await store.listVersions(plain.id);
    expect(lockedVersions, hasLength(1), reason: '锁定时不能丢掉历史版本');
    for (final NoteVersion version in lockedVersions) {
      final String raw = await store.readVersion(version);
      expect(raw, contains('locked: true'));
      expect(raw, contains('XIAOJI-LOCK-1:'));
      expect(raw, isNot(contains('第一版')));
      // 预览时能解密回明文，而不是显示密文符号。
      final Note? preview = await store.readVersionPlain(version);
      expect(preview, isNotNull);
      expect(preview!.body, '第一版');
    }

    // 解锁：密文 → 明文。旧密文版本必须一起解密，预览不再出现符号。
    await store.saveNote(plain.copyWith(body: '第三版'));
    final List<NoteVersion> plainVersions = await store.listVersions(plain.id);
    expect(plainVersions, hasLength(1));
    for (final NoteVersion version in plainVersions) {
      final String raw = await store.readVersion(version);
      expect(raw, isNot(contains('XIAOJI-LOCK-1:')));
      expect(raw, isNot(contains('locked: true')));
      final Note? preview = await store.readVersionPlain(version);
      expect(preview, isNotNull);
      expect(preview!.body, '第一版');
    }
  });

  test('syncVersionsLockState 加密锁定笔记遗留的明文版本，保留密文版本', () async {
    _mockCipherChannel();
    final NoteStore store = await _createStore();
    final Note locked = Note(
      id: 'n8',
      created: base,
      updated: base,
      locked: true,
      body: '${Note.lockEnvelopePrefix}AAA',
    );
    await store.saveNote(locked);
    final Directory dir = store.versionDirectoryOf(locked.id);
    await dir.create(recursive: true);
    // 旧版本锁定时留下的明文快照 + 一条正常密文快照。
    await File('${dir.path}/20261108-090000-000.md').writeAsString(
      Note(id: 'n8', created: base, updated: base, body: '旧明文内容').encode(),
    );
    await File('${dir.path}/20261108-090500-000.md').writeAsString(
      locked.copyWith(body: '${Note.lockEnvelopePrefix}BBB').encode(),
    );

    final int converted = await store.syncVersionsLockState(
      locked.id,
      locked: true,
    );
    expect(converted, 1);
    final List<NoteVersion> all = await store.listVersions(locked.id);
    expect(all, hasLength(2), reason: '明文版本应被加密而不是删除');
    final String plainRaw = await store.readVersion(
      all.firstWhere((NoteVersion v) => v.time == base),
    );
    expect(plainRaw, contains('XIAOJI-LOCK-1:${_enc('旧明文内容')}'));
    expect(plainRaw, isNot(contains('旧明文内容')));
    expect(
      await store.readVersion(
        all.firstWhere((NoteVersion v) => v.time != base),
      ),
      contains('XIAOJI-LOCK-1:BBB'),
    );
  });

  test('锁定时历史版本转换失败：取消锁定并保留原稿与历史', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('xiaoji/native');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.arguments['text'] == '旧稿') {
        throw PlatformException(code: 'seal_failed');
      }
      return 'sealed';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final store = await _createStore();
    final note = Note(id: 'history', created: base, updated: base, body: '当前稿');
    await store.saveNote(note.copyWith(body: '旧稿'));
    await store.saveNote(note);
    await expectLater(store.saveNote(note.copyWith(locked: true)),
        throwsA(isA<PlatformException>()));
    expect((await store.loadNotes()).single.body, '当前稿');
    final version = (await store.listVersions(note.id)).single;
    expect((await store.readVersionPlain(version))!.body, '旧稿');
  });

  test('readVersionPlain 解不开的密文版本返回 null', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const MethodChannel channel = MethodChannel('xiaoji/native');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'openText') {
        throw PlatformException(code: 'open_failed');
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final NoteStore store = await _createStore();
    final Note locked = Note(
      id: 'n9',
      created: base,
      updated: base,
      locked: true,
      body: '${Note.lockEnvelopePrefix}BAD',
    );
    await store.saveNote(locked);
    final Directory dir = store.versionDirectoryOf(locked.id);
    await dir.create(recursive: true);
    final File file = File('${dir.path}/20261108-090000-000.md');
    await file.writeAsString(locked.encode());
    final NoteVersion version = (await store.listVersions(locked.id)).single;
    expect(await store.readVersionPlain(version), isNull);
    final current = locked.copyWith(body: '${Note.lockEnvelopePrefix}CURRENT');
    await store.saveNote(current, keepHistory: false);
    expect(await store.restoreVersion(current, version), isNull);
    expect(await File(store.pathFor(current)).readAsString(), current.encode());
  });

  test('解锁状态恢复旧密文版本：解密写入且不会把笔记重新锁上', () async {
    _mockCipherChannel();
    final NoteStore store = await _createStore();
    final Note current = Note(
      id: 'n10',
      created: base,
      updated: base,
      body: '当前内容',
    );
    await store.saveNote(current);
    // 手工放一条「锁定时留下的密文版本」。
    final Directory dir = store.versionDirectoryOf(current.id);
    await dir.create(recursive: true);
    await File('${dir.path}/20261108-090000-000.md').writeAsString(
      Note(
        id: 'n10',
        created: base,
        updated: base,
        locked: true,
        title: '旧标题',
        body: '${Note.lockEnvelopePrefix}${_enc('旧内容')}',
      ).encode(),
    );
    final NoteVersion version = (await store.listVersions(current.id)).single;

    final Note? restored = await store.restoreVersion(current, version);
    expect(restored, isNotNull);
    expect(restored!.locked, isFalse, reason: '未锁定笔记恢复旧版本不能重新锁上');
    expect(restored.body, '旧内容');
    final String onDisk = await File(store.pathFor(current)).readAsString();
    expect(onDisk, isNot(contains('XIAOJI-LOCK-1:')));
    expect(onDisk, contains('旧内容'));
    // 恢复后版本目录也统一成明文状态。
    for (final NoteVersion v in await store.listVersions(current.id)) {
      expect(await store.readVersion(v), isNot(contains('XIAOJI-LOCK-1:')));
    }
  });

  test('锁定状态恢复旧明文版本：继续保持锁定并加密写入', () async {
    _mockCipherChannel();
    final NoteStore store = await _createStore();
    final Note current = Note(
      id: 'n11',
      created: base,
      updated: base,
      locked: true,
      title: '当前标题',
      body: '${Note.lockEnvelopePrefix}${_enc('当前内容')}',
    );
    await store.saveNote(current);
    // 手工放一条旧版本遗留的明文版本。
    final Directory dir = store.versionDirectoryOf(current.id);
    await dir.create(recursive: true);
    await File('${dir.path}/20261108-090000-000.md').writeAsString(
      Note(id: 'n11', created: base, updated: base, body: '旧明文').encode(),
    );
    final NoteVersion version = (await store.listVersions(current.id)).single;

    final Note? restored = await store.restoreVersion(
      current.copyWith(body: '当前内容'),
      version,
    );
    expect(restored, isNotNull);
    expect(restored!.locked, isTrue);
    expect(restored.body, '旧明文');
    final String onDisk = await File(store.pathFor(current)).readAsString();
    expect(onDisk, contains('locked: true'));
    expect(onDisk, contains('XIAOJI-LOCK-1:${_enc('旧明文')}'));
    // 遗留明文版本也被加密，磁盘上不再有明文快照。
    for (final NoteVersion v in await store.listVersions(current.id)) {
      final String raw = await store.readVersion(v);
      expect(raw, contains('XIAOJI-LOCK-1:'));
      expect(raw, isNot(contains('旧明文')));
    }
  });
}
