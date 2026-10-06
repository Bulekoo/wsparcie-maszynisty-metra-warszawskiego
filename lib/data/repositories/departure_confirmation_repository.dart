import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart';

import '../../models/day_type.dart';
import '../../models/departure_confirmation.dart';
import '../database_helper.dart';

class DepartureConfirmationRepository {
  static final _dateFormat = DateFormat('yyyy-MM-dd');

  /// Klucz daty potwierdzeń dla chwili [now] — data DOBY ROZKŁADOWEJ (patrz
  /// [serviceDay]), nie kalendarzowa. Kurs nocny 23:23→00:30 to jeden kurs
  /// jednej doby rozkładowej, więc jego potwierdzenia sprzed i po północy
  /// muszą leżeć pod tym samym kluczem: inaczej po północy
  /// `getConfirmationsForRun` nie widziało odjazdów potwierdzonych kwadrans
  /// wcześniej (zegar po powrocie z usterki tracił ✓ i stację wznowienia),
  /// Sytuacja ruchowa otwarta przed północą nasłuchiwała wczorajszej daty i
  /// nie dostawała nowych zgłoszeń, a ten sam przystanek mógł mieć dwa wpisy
  /// pod dwiema datami mimo unikalnego indeksu (runId, stopSequence, data).
  static String dateKeyFor(DateTime now) => _dateFormat.format(serviceDay(now));

  static String todayKey() => dateKeyFor(DateTime.now());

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

  /// Zwraca potwierdzenia dla danego kursu i bieżącej doby rozkładowej
  /// (patrz [dateKeyFor]), zmapowane po numerze sekwencji przystanku.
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
