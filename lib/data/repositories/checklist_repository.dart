import 'package:intl/intl.dart';

import '../../models/checklist.dart';
import '../database_helper.dart';

class ChecklistRepository {
  final _dateFormat = DateFormat('yyyy-MM-dd');

  Future<List<Checklist>> getChecklists() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query('checklists', orderBy: 'name');
    final checklists = <Checklist>[];
    for (final row in rows) {
      final checklist = Checklist.fromMap(row);
      final itemRows = await db.query(
        'checklist_items',
        where: 'checklistId = ?',
        whereArgs: [checklist.id],
        orderBy: 'sortOrder',
      );
      checklists.add(checklist.copyWith(
        items: itemRows.map(ChecklistItem.fromMap).toList(),
      ));
    }
    return checklists;
  }

  Future<Set<int>> getCompletedItemIds(int checklistId, DateTime date) async {
    final db = await DatabaseHelper.instance.database;
    final dateStr = _dateFormat.format(date);
    final rows = await db.rawQuery('''
      SELECT cc.checklistItemId AS itemId
      FROM checklist_completions cc
      INNER JOIN checklist_items ci ON ci.id = cc.checklistItemId
      WHERE ci.checklistId = ? AND cc.completionDate = ?
    ''', [checklistId, dateStr]);
    return rows.map((r) => r['itemId'] as int).toSet();
  }

  Future<void> setItemChecked(int itemId, DateTime date, bool checked) async {
    final db = await DatabaseHelper.instance.database;
    final dateStr = _dateFormat.format(date);
    if (checked) {
      await db.insert('checklist_completions', {
        'checklistItemId': itemId,
        'completionDate': dateStr,
        'checkedAt': DateTime.now().toIso8601String(),
      });
    } else {
      await db.delete(
        'checklist_completions',
        where: 'checklistItemId = ? AND completionDate = ?',
        whereArgs: [itemId, dateStr],
      );
    }
  }
}
