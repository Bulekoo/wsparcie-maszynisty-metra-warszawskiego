import '../../models/shift_motion_sample.dart';
import '../database_helper.dart';

class ShiftMotionSampleRepository {
  Future<void> insertSample(ShiftMotionSample sample) async {
    final db = await DatabaseHelper.instance.database;
    await db.insert('shift_motion_samples', sample.toMap());
  }

  Future<List<ShiftMotionSample>> getSamplesForShift(String shiftId) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'shift_motion_samples',
      where: 'shiftId = ?',
      whereArgs: [shiftId],
      orderBy: 'timestampMs',
    );
    return rows.map(ShiftMotionSample.fromMap).toList();
  }
}
