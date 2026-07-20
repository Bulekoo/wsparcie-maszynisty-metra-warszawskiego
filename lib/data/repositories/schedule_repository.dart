import '../../models/metro_line.dart';
import '../../models/stop_time.dart';
import '../../models/train_run.dart';
import '../database_helper.dart';

class ScheduleRepository {
  Future<List<MetroLine>> getLines() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query('metro_lines', orderBy: 'name');
    return rows.map(MetroLine.fromMap).toList();
  }

  Future<List<TrainRun>> getRunsForLine(int lineId) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'train_runs',
      where: 'lineId = ?',
      whereArgs: [lineId],
      orderBy: 'runNumber',
    );
    return rows.map(TrainRun.fromMap).toList();
  }

  Future<TrainRun> getRunWithStops(int runId) async {
    final db = await DatabaseHelper.instance.database;
    final runRows = await db.query('train_runs', where: 'id = ?', whereArgs: [runId]);
    final run = TrainRun.fromMap(runRows.first);
    final stopRows = await db.query(
      'stop_times',
      where: 'runId = ?',
      whereArgs: [runId],
      orderBy: 'sequence',
    );
    return run.copyWith(stopTimes: stopRows.map(StopTime.fromMap).toList());
  }
}
