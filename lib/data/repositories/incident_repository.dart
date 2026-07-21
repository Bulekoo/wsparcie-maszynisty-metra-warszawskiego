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
}
