import '../../models/incident.dart';
import '../database_helper.dart';

class IncidentRepository {
  Future<int> addIncident(Incident incident) async {
    final db = await DatabaseHelper.instance.database;
    return db.insert('incidents', incident.toMap());
  }

  Future<List<Incident>> getIncidents() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query('incidents', orderBy: 'timestamp DESC');
    return rows.map(Incident.fromMap).toList();
  }

  Future<List<Incident>> getIncidentsForShift(String shiftId) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'incidents',
      where: 'shiftId = ?',
      whereArgs: [shiftId],
      orderBy: 'timestamp',
    );
    return rows.map(Incident.fromMap).toList();
  }

  Future<List<Incident>> getUnsyncedIncidents() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query('incidents', where: 'synced = 0');
    return rows.map(Incident.fromMap).toList();
  }

  Future<void> markSynced(int id) async {
    final db = await DatabaseHelper.instance.database;
    await db.update('incidents', {'synced': 1}, where: 'id = ?', whereArgs: [id]);
  }

  /// Zapamiętuje id dokumentu w Firestore po pierwszym udanym wypchnięciu —
  /// dzięki temu późniejsza edycja/usunięcie z tego samego urządzenia wie,
  /// który współdzielony dokument zaktualizować/skasować (patrz
  /// IncidentProvider.updateIncident/deleteIncident).
  Future<void> setFirestoreId(int id, String firestoreId) async {
    final db = await DatabaseHelper.instance.database;
    await db.update('incidents', {'firestoreId': firestoreId}, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> updateIncident(Incident incident) async {
    final db = await DatabaseHelper.instance.database;
    await db.update('incidents', incident.toMap(), where: 'id = ?', whereArgs: [incident.id]);
  }

  Future<void> deleteIncident(int id) async {
    final db = await DatabaseHelper.instance.database;
    await db.delete('incidents', where: 'id = ?', whereArgs: [id]);
  }
}
