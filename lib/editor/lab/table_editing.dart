import 'package:super_editor/super_editor.dart';

/// 表格的结构编辑：改单元格文字、增删行列。
///
/// [TableBlockNode] 对外是只读网格，所以这里的每个操作都返回**新节点**，
/// 由调用方用 `ReplaceNodeCommand` 一次性替换 —— 这样整次编辑只占一步
/// 撤销，而不是把每个新单元格都塞进历史里。
///
/// 新单元格的元数据（对齐方式等）抄自参照单元格：直接新建一个空
/// [TextNode] 会让新行/新列突然变成左对齐，和 Markdown 分隔行里写的
/// `:---:` 对不上。
abstract final class TableEditing {
  /// 新建一张 [rows]×[columns] 的空表，首行是表头。
  static TableBlockNode empty({int rows = 3, int columns = 3}) {
    return TableBlockNode(
      id: Editor.createNodeId(),
      cells: <List<TextNode>>[
        for (var r = 0; r < rows; r++)
          <TextNode>[
            for (var c = 0; c < columns; c++)
              TextNode(id: Editor.createNodeId(), text: AttributedText('')),
          ],
      ],
    );
  }

  /// 改写某一格的文字。
  ///
  /// 文字没变时原样返回（调用方据此跳过替换，不产生一条空的撤销记录）。
  /// 单元格里的行内样式会被重置为纯文本 —— 手机上改一格文字时保留
  /// 原来的粗体/链接既无意义，也很难让用户在弹层里感知。
  static TableBlockNode withCellText(
    TableBlockNode table, {
    required int row,
    required int column,
    required String text,
  }) {
    if (row < 0 || row >= table.rowCount) {
      return table;
    }
    if (column < 0 || column >= table.columnCount) {
      return table;
    }
    final TextNode cell = table.getCell(rowIndex: row, columnIndex: column);
    if (cell.text.toPlainText() == text) {
      return table;
    }
    final List<List<TextNode>> rows = _gridOf(table);
    rows[row][column] = _cellLike(cell, text: text);
    return _rebuild(table, rows);
  }

  /// 在第 [index] 行之前插入一空行；[index] 等于行数时追加到最后。
  ///
  /// 新行格子沿用上一行（没有上一行就用第一行）的对齐元数据。
  static TableBlockNode insertRow(TableBlockNode table, int index) {
    final List<List<TextNode>> rows = _gridOf(table);
    if (rows.isEmpty) {
      // 空表（理论上不会出现）：补一张最小表，别在 rows[0] 上抛异常。
      return empty(rows: 1, columns: 1);
    }
    final int at = index.clamp(0, rows.length);
    final List<TextNode> source = rows[at > 0 ? at - 1 : 0];
    rows.insert(
      at,
      <TextNode>[
        for (final TextNode cell in source) _cellLike(cell),
      ],
    );
    return _rebuild(table, rows);
  }

  /// 删除第 [row] 行；只剩一行时不动（0 行的表格没有合法 Markdown）。
  static TableBlockNode deleteRow(TableBlockNode table, int row) {
    if (table.rowCount <= 1 || row < 0 || row >= table.rowCount) {
      return table;
    }
    final List<List<TextNode>> rows = _gridOf(table)..removeAt(row);
    return _rebuild(table, rows);
  }

  /// 在第 [index] 列之前插入一空列；[index] 等于列数时追加到最后。
  ///
  /// 新列格子沿用左侧（没有左列就用第一列）的对齐元数据。
  static TableBlockNode insertColumn(TableBlockNode table, int index) {
    final List<List<TextNode>> rows = _gridOf(table);
    if (rows.isEmpty || rows.first.isEmpty) {
      return empty(rows: 1, columns: 1);
    }
    final int at = index.clamp(0, rows.first.length);
    for (final List<TextNode> row in rows) {
      final TextNode source = row[at > 0 ? at - 1 : 0];
      row.insert(at, _cellLike(source));
    }
    return _rebuild(table, rows);
  }

  /// 删除第 [column] 列；只剩一列时不动。
  static TableBlockNode deleteColumn(TableBlockNode table, int column) {
    if (table.columnCount <= 1 ||
        column < 0 ||
        column >= table.columnCount) {
      return table;
    }
    final List<List<TextNode>> rows = _gridOf(table);
    for (final List<TextNode> row in rows) {
      row.removeAt(column);
    }
    return _rebuild(table, rows);
  }

  /// 把只读网格复制成可改的二维表。
  static List<List<TextNode>> _gridOf(TableBlockNode table) {
    return <List<TextNode>>[
      for (var r = 0; r < table.rowCount; r++)
        <TextNode>[
          for (var c = 0; c < table.columnCount; c++)
            table.getCell(rowIndex: r, columnIndex: c),
        ],
    ];
  }

  /// 以 [source] 为模板造一格：新 id、可选新文字，其余元数据照抄。
  static TextNode _cellLike(TextNode source, {String? text}) {
    return TextNode(
      id: Editor.createNodeId(),
      text: AttributedText(text ?? ''),
      metadata: Map<String, dynamic>.from(source.metadata),
    );
  }

  static TableBlockNode _rebuild(
    TableBlockNode table,
    List<List<TextNode>> rows,
  ) {
    // 保持同一个 nodeId 与元数据：布局缓存、选区、分享长图里的定位都按 id
    // 认块，表格自身的 metadata（blockType 等）也不能在这一步丢掉。
    return TableBlockNode(
      id: table.id,
      cells: rows,
      metadata: Map<String, dynamic>.from(table.metadata),
    );
  }
}
