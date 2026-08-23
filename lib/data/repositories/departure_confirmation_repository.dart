import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart';

import '../../models/departure_confirmation.dart';
import '../database_helper.dart';

class DepartureConfirmationRepository {
  static final _dateFormat = DateFormat('yyyy-MM-dd');

  static String todayKey() => _dateFormat.format(DateTime.now());

  Future<void> confirmDeparture({
    required int runId,
    required int stopSequence,
    required int actualSeconds,
    required int deltaSeconds,
    required String stationName,
    String? shiftId,
    int? followingDeficitSeconds,
  }) async {
    final db = await DatabaseHelper.instance.database;
    await db.insert(
      'departure_confirmations',
      DepartureConfirmation(
        runId: runId,
        stopSequence: stopSequence,
        confirmationDate: todayKey(),
        actualSeconds: actualSeconds,
        deltaSeconds: deltaSeconds,
        shiftId: shiftId,
        stationName: stationName,
        followingDeficitSeconds: followingDeficitSeconds,
      ).toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Zwraca potwierdzenia dla danego kursu i dzisiejszej daty, zmapowane po numerze sekwencji przystanku.
  Future<Map<int, DepartureConfirmation>> getConfirmationsForRun(int runId) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'departure_confirmations',
      where: 'runId = ? AND confirmationDate = ?',
      whereArgs: [runId, todayKey()],
    );
    final result = <int, DepartureConfirmation>{};
    for (final row in rows) {
      final c = DepartureConfirmation.fromMap(row);
      result[c.stopSequence] = c;
    }
    return result;
  }

  /// Zwraca wszystkie potwierdzenia zarejestrowane podczas danej zmiany, w kolejności chronologicznej.
  Future<List<DepartureConfirmation>> getConfirmationsForShift(String shiftId) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'departure_confirmations',
      where: 'shiftId = ?',
      whereArgs: [shiftId],
      orderBy: 'actualSeconds',
    );
    return rows.map(DepartureConfirmation.fromMap).toList();
  }
}
