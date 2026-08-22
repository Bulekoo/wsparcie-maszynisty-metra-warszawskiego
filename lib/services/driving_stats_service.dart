import '../data/repositories/fleet_repository.dart';
import '../data/repositories/metro_geometry_repository.dart';
import '../data/repositories/shift_repository.dart';
import '../models/driving_stats_result.dart';
import '../utils/driving_stats_calculator.dart';

/// Cienki wrapper I/O wokół computeDrivingStats — pobiera całą historię
/// służb użytkownika, geometrię M1/M2 i rozwiązuje numery pociągów na
/// modele taboru, zanim odda to do czystej funkcji liczącej.
class DrivingStatsService {
  Future<DrivingStatsResult> getStatsForUser(String uid) async {
    final shifts = await ShiftRepository().getShiftsForUser(uid);

    final geometryRepo = MetroGeometryRepository();
    final geometryByLine = {
      'm1': await geometryRepo.getLine('m1'),
      'm2': await geometryRepo.getLine('m2'),
    };

    final fleetRepo = FleetRepository();
    final trainNumbers = shifts.map((s) => s.trainNumber).whereType<String>().toSet();
    final modelGroupByTrainNumber = <String, String?>{};
    for (final number in trainNumbers) {
      modelGroupByTrainNumber[number] = (await fleetRepo.findTrainByNumber(number))?.modelGroup;
    }

    return computeDrivingStats(
      shifts: shifts,
      geometryByLine: geometryByLine,
      modelGroupByTrainNumber: modelGroupByTrainNumber,
    );
  }
}
