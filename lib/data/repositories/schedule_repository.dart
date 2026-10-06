import 'package:sqflite/sqflite.dart';

import '../../models/metro_line.dart';
import '../../models/station.dart';
import '../../models/stop_time.dart';
import '../../models/train_run.dart';
import '../../utils/service_day_seconds.dart';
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
  /// Porządek wg [kServiceDaySecondsSql], NIE wg samego `startSeconds` ani
  /// `isNight ASC`: kursy po północy mają `startSeconds` zapisane jako "goła"
  /// godzina zegarowa (720 = 0:12), więc sam startSeconds wrzuciłby je na
  /// SAM POCZĄTEK listy, a flaga isNight nie jest w danych wiarygodna (21
  /// kursów 00:02–02:31 ma isNight=0, m.in. wszystkie powszednie i
  /// niedzielne) — z `isNight ASC` te kursy też lądowały na indeksie 0,
  /// przez co zegar auto-wybierał zakończony kurs 23:16, a "następny kurs"
  /// po nim był null, choć kurs 00:02 istniał. Godzina sama mówi prawdę:
  /// wszystko przed 3:00 to końcówka doby rozkładowej (patrz
  /// service_day_seconds.dart).
  Future<List<TrainRun>> getRunsForObieg(int lineId, String dayType, String obiegNumber) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'train_runs',
      where: 'lineId = ? AND dayType = ? AND obiegNumber = ?',
      whereArgs: [lineId, dayType, obiegNumber],
      orderBy: '$kServiceDaySecondsSql ASC, id ASC',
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
      orderBy: '$kServiceDaySecondsSql ASC, id ASC',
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
