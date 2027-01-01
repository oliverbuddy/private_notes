import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoji/data/note_repository.dart';
import 'package:xiaoji/data/note_store.dart';
import 'package:xiaoji/models/note.dart';

/// 构造一条笔记；id 手工给，避免依赖随机数。
Note _note(
  String id, {
  String body = '',
  List<String> tags = const <String>[],
  bool pinned = false,
  DateTime? updated,
}) {
  final created = DateTime(2026, 10, 31, 9, 0);
  return Note(
    id: id,
    created: created,
    updated: updated ?? created,
    tags: tags,
    pinned: pinned,
    body: body,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  late NoteStore store;
  late NoteRepository repo;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('xiaoji_repo_');
    store = await NoteStore.openAt(tempDir);
    repo = NoteRepository(store);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<void> seed(List<Note> notes) async {
    for (final note in notes) {
      await store.saveNote(note);
    }
    await repo.load();
  }

  group('边界：搜索', () {
    test('英文关键字大小写不敏感', () async {
      await seed(<Note>[
        _note('a', body: 'Hello Flutter World'),
        _note('b', body: '今天去了西湖'),
      ]);

      repo.setQuery('flutter');
      expect(repo.visibleNotes.map((note) => note.id), <String>['a']);

      repo.setQuery('FLUTTER');
      expect(repo.visibleNotes.map((note) => note.id), <String>['a']);
    });

    test('命中标签名', () async {
      await seed(<Note>[
        _note('a', body: '正文和关键字无关', tags: const <String>['旅行']),
        _note('b', body: '也不相关'),
      ]);
      repo.setQuery('旅行');
      expect(repo.visibleNotes.map((note) => note.id), <String>['a']);
    });

    test('命中正文中文片段', () async {
      await seed(<Note>[
        _note('a', body: '今天去了西湖，人很多'),
        _note('b', body: '明天开会'),
      ]);
      repo.setQuery('西湖');
      expect(repo.visibleNotes.map((note) => note.id), <String>['a']);
    });

    test('空查询返回全部且 isSearching 为 false', () async {
      await seed(<Note>[_note('a', body: 'x'), _note('b', body: 'y')]);
      repo.setQuery('');
      expect(repo.visibleNotes.length, 2);
      expect(repo.isSearching, isFalse);
    });

    test('纯空格查询返回全部且 isSearching 为 false', () async {
      await seed(<Note>[_note('a', body: 'x'), _note('b', body: 'y')]);
      repo.setQuery('   ');
      expect(repo.visibleNotes.length, 2);
      expect(repo.isSearching, isFalse);
    });

    test('搜索无命中时结果为空', () async {
      await seed(<Note>[_note('a', body: 'x')]);
      repo.setQuery('不存在的词');
      expect(repo.visibleNotes, isEmpty);
    });

    test('空白正文的笔记不会因为摘要判空而误命中', () async {
      await seed(<Note>[
        _note('empty', body: '   \n\t '),
        _note('text', body: '有内容'),
      ]);
      repo.setQuery('   ');
      expect(repo.visibleNotes.length, 2);
    });

    test('标题命中排在正文命中之前（即使正文那条更新）', () async {
      await seed(<Note>[
        _note(
          'body-hit',
          body: '这里只是提到 flutter 一次',
          updated: DateTime(2026, 11, 2),
        ),
        _note(
          'title-hit',
          body: 'flutter 入门\n正文内容',
          updated: DateTime(2026, 11, 1),
        ),
      ]);

      repo.setQuery('flutter');
      expect(
        repo.visibleNotes.map((note) => note.id).toList(),
        <String>['title-hit', 'body-hit'],
        reason: '标题就是关键词的笔记应该排前面',
      );
    });

    test('标签命中排在正文命中之前', () async {
      await seed(<Note>[
        _note(
          'body-hit',
          // 关键词必须在首行之后：首行算「标题」，那是更高一档的相关度。
          body: '今天随手记\n这里提到旅行',
          updated: DateTime(2026, 11, 2),
        ),
        _note(
          'tag-hit',
          body: '完全不相关',
          tags: const <String>['旅行'],
          updated: DateTime(2026, 11, 1),
        ),
      ]);

      repo.setQuery('旅行');
      expect(
        repo.visibleNotes.map((note) => note.id).toList(),
        <String>['tag-hit', 'body-hit'],
      );
    });

    test('同档相关度内仍按时间倒序，置顶始终第一', () async {
      await seed(<Note>[
        _note('old', body: 'flutter 旧', updated: DateTime(2026, 11, 1)),
        _note('new', body: 'flutter 新', updated: DateTime(2026, 11, 3)),
        _note(
          'pinned',
          body: '只是提到 flutter',
          pinned: true,
          updated: DateTime(2026, 10, 1),
        ),
      ]);

      repo.setQuery('flutter');
      expect(
        repo.visibleNotes.map((note) => note.id).toList(),
        <String>['pinned', 'new', 'old'],
        reason: '置顶优先于相关度；同档内按更新时间',
      );
    });
  });

  group('边界：标签筛选', () {
    test('标签筛选叠加搜索关键字', () async {
      await seed(<Note>[
        _note('a', body: '会议记录', tags: const <String>['工作']),
        _note('b', body: '会议记录', tags: const <String>['生活']),
        _note('c', body: '随手一记', tags: const <String>['工作']),
      ]);

      repo.setActiveTag('工作');
      expect(repo.visibleNotes.map((note) => note.id).toSet(), <String>{'a', 'c'});

      repo.setQuery('会议');
      expect(repo.visibleNotes.map((note) => note.id), <String>['a']);

      repo.setQuery('');
      repo.setActiveTag(null);
      expect(repo.visibleNotes.length, 3);
    });

    test('筛选到不存在的标签时结果为空', () async {
      await seed(<Note>[_note('a', body: 'x', tags: const <String>['工作'])]);
      repo.setActiveTag('不存在');
      expect(repo.visibleNotes, isEmpty);
    });

    test('标签云按出现次数降序、次数相同按名称升序', () async {
      await seed(<Note>[
        _note('a', tags: const <String>['a', 'b']),
        _note('b', tags: const <String>['a']),
        _note('c', tags: const <String>['b', 'c']),
      ]);
      expect(repo.tags, <String>['a', 'b', 'c']);
    });

    test('没有标签时标签云为空', () async {
      await seed(<Note>[_note('a', body: 'x')]);
      expect(repo.tags, isEmpty);
    });
  });

  group('边界：排序', () {
    test('置顶优先，其余按 updated 倒序', () async {
      // 读盘时 updated 不会早于 created（Note.decode 会夹紧），
      // 这里的时间都要晚于 _note 默认的 created。
      await seed(<Note>[
        _note('old', body: 'old', updated: DateTime(2026, 11, 1)),
        _note('new', body: 'new', updated: DateTime(2026, 11, 5)),
        _note(
          'pinnedOld',
          body: 'pinned',
          pinned: true,
          updated: DateTime(2026, 10, 31, 10),
        ),
      ]);
      expect(
        repo.visibleNotes.map((note) => note.id).toList(),
        <String>['pinnedOld', 'new', 'old'],
      );
    });

    test('两条都置顶时按 updated 倒序', () async {
      await seed(<Note>[
        _note('p1', body: '1', pinned: true, updated: DateTime(2026, 11, 2)),
        _note('p2', body: '2', pinned: true, updated: DateTime(2026, 11, 9)),
      ]);
      expect(
        repo.visibleNotes.map((note) => note.id).toList(),
        <String>['p2', 'p1'],
      );
    });

    test('updated 相同时按 id 升序，顺序稳定', () async {
      final DateTime same = DateTime(2026, 11, 5);
      await seed(<Note>[
        _note('b', body: 'b', updated: same),
        _note('c', body: 'c', updated: same),
        _note('a', body: 'a', updated: same),
      ]);
      expect(
        repo.visibleNotes.map((note) => note.id).toList(),
        <String>['a', 'b', 'c'],
      );
    });
  });

  group('边界：回收站', () {
    for (final undo in [false, true]) {
      final action = undo ? '撤销删除' : '还原';

      Future<void> restore() async {
        final entry = (await repo.loadTrash()).single;
        if (undo) {
          await repo.undoDelete(entry.id);
        } else {
          await repo.restoreFromTrash(entry);
        }
      }

      test('首页删除后$action能找回原稿', () async {
        await seed([_note('a', body: '原稿')]);
        await repo.remove(repo.visibleNotes.single);
        expect(repo.visibleNotes, isEmpty);
        await restore();
        expect((await store.loadNotes()).single.body, '原稿');
        expect(await repo.loadTrash(), isEmpty);
      });

      test('从备份恢复同一 ID 后$action不能覆盖新稿', () async {
        await seed([_note('a', body: '原稿')]);
        final assets = store.assetDirectoryOf('a');
        await assets.create(recursive: true);
        final image = File('${assets.path}/1.png');
        await image.writeAsBytes([1]);
        final zip = await store.backup.buildExportZip();
        await repo.remove(repo.visibleNotes.single);
        await repo.restoreFromZip(zip);
        expect(repo.visibleNotes.single.body, '原稿');
        await repo.upsert(_note('a', body: '新稿'));
        await image.writeAsBytes([2]);
        await restore();
        expect((await store.loadNotes()).single.body, '新稿');
        expect(await image.readAsBytes(), [2]);
        expect((await repo.loadTrash()).single.title, '原稿');
      });
    }
  });

  group('边界：内存视图', () {
    test('notes 返回不可修改列表', () async {
      await seed(<Note>[_note('a', body: 'x')]);
      expect(repo.notes, isA<List<Note>>());
      expect(() => repo.notes.add(_note('x')), throwsUnsupportedError);
    });

    test('upsert 新笔记后立即出现在可见列表里', () async {
      await seed(<Note>[]);
      await repo.upsert(_note('n1', body: '新笔记'));
      expect(repo.visibleNotes.map((note) => note.id), <String>['n1']);
      expect(await store.loadNotes(), hasLength(1));
    });

    test('load 之前 isLoading 为 true，之后为 false', () async {
      expect(repo.isLoading, isTrue);
      await repo.load();
      expect(repo.isLoading, isFalse);
    });

    test('togglePin 会翻转置顶状态', () async {
      await seed(<Note>[_note('a', body: 'x')]);
      final updated = await repo.togglePin(repo.visibleNotes.single);
      expect(updated.pinned, isTrue);
      expect(repo.visibleNotes.single.pinned, isTrue);
    });

    test('togglePin 不改 updated（置顶不算内容更新）', () async {
      final DateTime updatedAt = DateTime(2026, 11, 5, 8, 30);
      await seed(<Note>[_note('a', body: 'x', updated: updatedAt)]);

      final Note pinned = await repo.togglePin(repo.visibleNotes.single);
      expect(pinned.pinned, isTrue);
      expect(pinned.updated, updatedAt, reason: '置顶不能刷新「最近更新」时间');

      final Note unpinned = await repo.togglePin(pinned);
      expect(unpinned.pinned, isFalse);
      expect(unpinned.updated, updatedAt, reason: '取消置顶也不能刷新更新时间');
    });
  });
}
