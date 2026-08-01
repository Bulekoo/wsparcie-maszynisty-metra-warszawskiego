import 'package:sqflite/sqflite.dart';

import '../../models/metro_line.dart';
import '../../models/station.dart';
import '../../models/stop_time.dart';
import '../../models/train_run.dart';
import '../database_helper.dart';

class ScheduleRepository {
  Future<List<MetroLine>> getLines() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query('metro_lines', orderBy: 'name');
    return rows.map(MetroLine.fromMap).toList();
  }

  Future<List<Station>> getStations(int lineId) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'stations',
      where: 'lineId = ?',
      whereArgs: [lineId],
      orderBy: 'sequence',
    );
    return rows.map(Station.fromMap).toList();
  }

  Future<Map<String, String>> getStationNames(int lineId) async {
    final stations = await getStations(lineId);
    return {for (final s in stations) s.code: s.name};
  }

  /// Zwraca listę unikalnych numerów obiegów dla danej linii i typu dnia,
  /// wraz z informacją, czy dla danego numeru istnieje kurs nocny.
  Future<List<ObiegSummary>> getObiegNumbers(int lineId, String dayType) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.rawQuery('''
      SELECT obiegNumber, MAX(isNight) AS hasNight
      FROM train_runs
      WHERE lineId = ? AND dayType = ?
      GROUP BY obiegNumber
      ORDER BY CAST(REPLACE(REPLACE(obiegNumber, 'D', ''), 'S', '') AS INTEGER), obiegNumber
    ''', [lineId, dayType]);
    return rows
        .map((r) => ObiegSummary(
              obiegNumber: r['obiegNumber'] as String,
              hasNight: (r['hasNight'] as int) == 1,
            ))
        .toList();
  }

  /// Zwraca wszystkie kursy (przejazdy w ciągu dnia) danego obiegu, posortowane wg godziny startu.
  ///
  /// `isNight ASC` przed `startSeconds` — kursy nocne mają `startSeconds`
  /// zapisane jako "goła" godzina zegarowa po północy (np. 720 = 0:12), bo
  /// tak wygląda w danych źródłowych rozkładu, więc sortowanie samym
  /// startSeconds wrzuciłoby je na SAM POCZĄTEK listy (720 < 5:00). Realnie
  /// są to jednak ostatnie kursy danego dnia rozkładowego (piątek/sobota
  /// itd. trwa aż do ok. 3:00 następnej doby) — ten porządek trzyma je na
  /// końcu, tak jak wygląda to na prawdziwej płachcie.
  Future<List<TrainRun>> getRunsForObieg(int lineId, String dayType, String obiegNumber) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'train_runs',
      where: 'lineId = ? AND dayType = ? AND obiegNumber = ?',
      whereArgs: [lineId, dayType, obiegNumber],
      orderBy: 'isNight ASC, startSeconds ASC',
    );
    final runs = <TrainRun>[];
    for (final row in rows) {
      final run = TrainRun.fromMap(row);
      runs.add(await _withStops(db, run));
    }
    return runs;
  }

  /// Zwraca wszystkie kursy danej linii i typu dnia, niezależnie od obiegu —
  /// używane przez widok "Sytuacja ruchowa", który pokazuje wszystkie
  /// aktualnie jeżdżące składy naraz.
  Future<List<TrainRun>> getAllRunsForDay(int lineId, String dayType) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'train_runs',
      where: 'lineId = ? AND dayType = ?',
      whereArgs: [lineId, dayType],
      orderBy: 'isNight ASC, startSeconds ASC',
    );
    final runs = <TrainRun>[];
    for (final row in rows) {
      final run = TrainRun.fromMap(row);
      runs.add(await _withStops(db, run));
    }
    return runs;
  }

  Future<TrainRun> getRunWithStops(int runId) async {
    final db = await DatabaseHelper.instance.database;
    final runRows = await db.query('train_runs', where: 'id = ?', whereArgs: [runId]);
    return _withStops(db, TrainRun.fromMap(runRows.first));
  }

  Future<TrainRun> _withStops(Database db, TrainRun run) async {
    final stopRows = await db.query(
      'stop_times',
      where: 'runId = ?',
      whereArgs: [run.id],
      orderBy: 'sequence',
    );
    return run.copyWith(stopTimes: stopRows.map(StopTime.fromMap).toList());
  }
}

class ObiegSummary {
  final String obiegNumber;
  final bool hasNight;

  ObiegSummary({required this.obiegNumber, required this.hasNight});
}
