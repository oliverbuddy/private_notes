import 'package:flutter_test/flutter_test.dart';
import 'package:super_editor/super_editor.dart';
import 'package:xiaoji/editor/lab/table_editing.dart';
import 'package:xiaoji/editor/lab/xiaoji_markdown.dart';

/// 表格结构编辑：改格子、增删行列。
///
/// 这些操作都返回新节点、由调用方整块替换（一步撤销），所以这里只验
/// 节点层面的结果：行列数、单元格归属、对齐元数据、nodeId 是否保持。
void main() {
  TableBlockNode tableOf(String markdown) {
    final MutableDocument document = deserializeXiaojiMarkdown(markdown);
    return document.whereType<TableBlockNode>().single;
  }

  String cellText(TableBlockNode table, int row, int column) =>
      table.getCell(rowIndex: row, columnIndex: column).text.toPlainText();

  group('TableEditing.empty', () {
    test('默认 3×3，首行是表头', () {
      final TableBlockNode table = TableEditing.empty();
      expect(table.rowCount, 3);
      expect(table.columnCount, 3);
      expect(cellText(table, 0, 0), '');
      expect(
        table.metadata[NodeMetadata.blockType],
        tableBlockAttribution,
        reason: '新建表格必须带表格块类型，否则序列化不认识它',
      );
    });
  });

  group('TableEditing.withCellText', () {
    test('只改目标格，其它格与 nodeId 保持不变', () {
      final TableBlockNode table = tableOf(
        '| 名称 | 数量 |\n| --- | --- |\n| 苹果 | 3 |',
      );
      final TableBlockNode updated = TableEditing.withCellText(
        table,
        row: 1,
        column: 0,
        text: '香蕉',
      );
      expect(updated.id, table.id, reason: '换 id 会让布局与选区对不上');
      expect(updated.rowCount, 2);
      expect(updated.columnCount, 2);
      expect(cellText(updated, 0, 0), '名称');
      expect(cellText(updated, 1, 0), '香蕉');
      expect(cellText(updated, 1, 1), '3');
    });

    test('文字没变时原样返回，不产生空的撤销记录', () {
      final TableBlockNode table = tableOf('| a |\n| --- |\n| b |');
      expect(
        identical(
          TableEditing.withCellText(table, row: 1, column: 0, text: 'b'),
          table,
        ),
        isTrue,
      );
    });

    test('越界坐标原样返回，不抛异常', () {
      final TableBlockNode table = TableEditing.empty();
      expect(
        identical(
          TableEditing.withCellText(table, row: 9, column: 0, text: 'x'),
          table,
        ),
        isTrue,
      );
      expect(
        identical(
          TableEditing.withCellText(table, row: 0, column: -1, text: 'x'),
          table,
        ),
        isTrue,
      );
    });
  });

  group('增删行', () {
    test('在中间插行：新行为空，上下内容不动', () {
      final TableBlockNode table = tableOf(
        '| 表头 |\n| --- |\n| 第一行 |\n| 第二行 |',
      );
      final TableBlockNode updated = TableEditing.insertRow(table, 2);
      expect(updated.rowCount, 4);
      expect(cellText(updated, 1, 0), '第一行');
      expect(cellText(updated, 2, 0), '', reason: '新插入的行应该是空的');
      expect(cellText(updated, 3, 0), '第二行');
    });

    test('插到末尾等同追加', () {
      final TableBlockNode table = TableEditing.empty(rows: 2, columns: 2);
      final TableBlockNode updated = TableEditing.insertRow(table, 2);
      expect(updated.rowCount, 3);
    });

    test('删除行：表头保留，后面的行上移', () {
      final TableBlockNode table = tableOf(
        '| 表头 |\n| --- |\n| 第一行 |\n| 第二行 |',
      );
      final TableBlockNode updated = TableEditing.deleteRow(table, 1);
      expect(updated.rowCount, 2);
      expect(cellText(updated, 0, 0), '表头');
      expect(cellText(updated, 1, 0), '第二行');
    });

    test('只剩一行时删除行不生效', () {
      final TableBlockNode table = TableEditing.empty(rows: 1, columns: 2);
      expect(identical(TableEditing.deleteRow(table, 0), table), isTrue);
    });
  });

  group('增删列', () {
    test('在中间插列：每行都多一格，左右内容不动', () {
      final TableBlockNode table = tableOf(
        '| A | B |\n| --- | --- |\n| 1 | 2 |',
      );
      final TableBlockNode updated = TableEditing.insertColumn(table, 1);
      expect(updated.columnCount, 3);
      expect(cellText(updated, 0, 0), 'A');
      expect(cellText(updated, 0, 1), '');
      expect(cellText(updated, 0, 2), 'B');
      expect(cellText(updated, 1, 2), '2');
    });

    test('删除列', () {
      final TableBlockNode table = tableOf(
        '| A | B |\n| --- | --- |\n| 1 | 2 |',
      );
      final TableBlockNode updated = TableEditing.deleteColumn(table, 0);
      expect(updated.columnCount, 1);
      expect(cellText(updated, 0, 0), 'B');
      expect(cellText(updated, 1, 0), '2');
    });

    test('只剩一列时删除列不生效', () {
      final TableBlockNode table = TableEditing.empty(rows: 2, columns: 1);
      expect(identical(TableEditing.deleteColumn(table, 0), table), isTrue);
    });
  });

  group('对齐元数据', () {
    test('新行/新列继承参照格的对齐方式', () {
      // 第一列左对齐、第二列居中。
      final TableBlockNode table = tableOf(
        '| A | B |\n| :--- | :---: |\n| 1 | 2 |',
      );
      final TableBlockNode rowAdded = TableEditing.insertRow(table, 2);
      final TableBlockNode columnAdded = TableEditing.insertColumn(rowAdded, 2);
      expect(
        columnAdded.getCell(rowIndex: 2, columnIndex: 0).metadata[
            TextNodeMetadata.textAlign],
        table.getCell(rowIndex: 1, columnIndex: 0).metadata[
            TextNodeMetadata.textAlign],
      );
      expect(
        columnAdded.getCell(rowIndex: 1, columnIndex: 2).metadata[
            TextNodeMetadata.textAlign],
        table.getCell(rowIndex: 1, columnIndex: 1).metadata[
            TextNodeMetadata.textAlign],
      );
    });
  });

  group('写回 Markdown', () {
    test('新建的空表格保存重开后仍是 3×3', () {
      final MutableDocument document = MutableDocument(
        nodes: <DocumentNode>[TableEditing.empty()],
      );
      final String markdown = serializeDocumentToXiaojiMarkdown(document);
      final MutableDocument reopened = deserializeXiaojiMarkdown(markdown);
      final TableBlockNode table =
          reopened.whereType<TableBlockNode>().single;
      expect(table.rowCount, 3);
      expect(table.columnCount, 3);
    });
    test('改字与插行都能序列化回 GFM 表格', () {
      final MutableDocument document = deserializeXiaojiMarkdown(
        '| A | B |\n| --- | --- |\n| 1 | 2 |',
      );
      final TableBlockNode table = document.whereType<TableBlockNode>().single;
      final TableBlockNode edited = TableEditing.withCellText(
        TableEditing.insertRow(table, 2),
        row: 2,
        column: 0,
        text: '新行',
      );
      document.replaceNodeById(table.id, edited);

      final String markdown = serializeDocumentToXiaojiMarkdown(document);
      expect(markdown, contains('| 新行 |'));
      expect(markdown, contains('| A | B |'));
      // 表头、分隔行、原数据行、新行 = 4 行以竖线开头的文本。
      final int tableLines = markdown
          .split('\n')
          .where((String line) => line.trimLeft().startsWith('|'))
          .length;
      expect(tableLines, 4);
    });

    test('删除整张表的落地方式：替换成空段落仍是合法文档', () {
      final MutableDocument document = deserializeXiaojiMarkdown(
        '开头。\n\n| A |\n| --- |\n| 1 |\n\n结尾。',
      );
      final TableBlockNode table = document.whereType<TableBlockNode>().single;
      document.replaceNodeById(
        table.id,
        ParagraphNode(id: table.id, text: AttributedText('')),
      );
      final String markdown = serializeDocumentToXiaojiMarkdown(document);
      expect(markdown, isNot(contains('| --- |')));
      expect(markdown, contains('开头。'));
      expect(markdown, contains('结尾。'));
    });
  });
}
