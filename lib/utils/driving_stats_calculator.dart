import '../models/driving_stats_result.dart';
import '../models/metro_line_geometry.dart';
import '../models/shift.dart';

/// Próg "na czas" tej samej wysokości co w shift_report_screen.dart, żeby
/// zbiorcza punktualność karierowa liczyła się tak samo jak ta pokazywana
/// per-służba.
const _onTimeThresholdSeconds = 30;

/// Odległość między dwoma stacjami na danej linii geometrii — dopasowanie
/// po nazwie (jedyny wspólny klucz z Shift.departures, patrz komentarz w
/// planie). Zwraca null, gdy któraś nazwa nie istnieje w tej geometrii
/// (np. przystanek spoza normalnej trasy) — odcinek jest wtedy pomijany,
/// nie liczony jako błąd.
double? _legDistanceKm(MetroLineGeometry geometry, String from, String to) {
  double? distFor(String name) {
    for (final station in geometry.stations) {
      if (station.name == name) return station.distKm;
    }
    return null;
  }

  final fromDist = distFor(from);
  final toDist = distFor(to);
  if (fromDist == null || toDist == null) return null;
  return (toDist - fromDist).abs();
}

/// Czysta funkcja licząca statystyki kariery — bez żadnego I/O, żeby dało
/// się ją testować na syntetycznych danych. Wywołujący (DrivingStatsService)
/// wcześniej rozwiązuje wszystkie asynchroniczne zależności (Firestore,
/// assets, kolejne modele taboru) do zwykłych map.
DrivingStatsResult computeDrivingStats({
  required List<Shift> shifts,
  required Map<String, MetroLineGeometry> geometryByLine,
  required Map<String, String?> modelGroupByTrainNumber,
}) {
  final completed = shifts.where((s) => s.endedAt != null).toList();
  if (completed.isEmpty) return DrivingStatsResult.empty;

  var totalKm = 0.0;
  final kmByLine = <String, double>{};
  var totalDepartures = 0;
  var onTimeDepartures = 0;
  final modelGroupCounts = <String, int>{};

  for (final shift in completed) {
    final geometry = geometryByLine[shift.lineName.toLowerCase()];
    if (geometry != null) {
      for (var i = 0; i < shift.departures.length - 1; i++) {
        final legKm = _legDistanceKm(
          geometry,
          shift.departures[i].stationName,
          shift.departures[i + 1].stationName,
        );
        if (legKm == null) continue;
        totalKm += legKm;
        kmByLine[shift.lineName] = (kmByLine[shift.lineName] ?? 0) + legKm;
      }
    }

    for (final departure in shift.departures) {
      totalDepartures++;
      if (departure.deltaSeconds.abs() <= _onTimeThresholdSeconds) onTimeDepartures++;
    }

    final trainNumber = shift.trainNumber;
    if (trainNumber != null && trainNumber.isNotEmpty) {
      final modelGroup = modelGroupByTrainNumber[trainNumber];
      if (modelGroup != null) {
        modelGroupCounts[modelGroup] = (modelGroupCounts[modelGroup] ?? 0) + 1;
      }
    }
  }

  String? mostDrivenModelGroup;
  var mostDrivenModelGroupCount = 0;
  for (final entry in modelGroupCounts.entries) {
    if (entry.value > mostDrivenModelGroupCount) {
      mostDrivenModelGroup = entry.key;
      mostDrivenModelGroupCount = entry.value;
    }
  }

  return DrivingStatsResult(
    totalKm: totalKm,
    kmByLine: kmByLine,
    totalShifts: completed.length,
    totalDepartures: totalDepartures,
    onTimePercentage: totalDepartures == 0 ? 0 : (onTimeDepartures / totalDepartures) * 100,
    mostDrivenModelGroup: mostDrivenModelGroup,
    mostDrivenModelGroupCount: mostDrivenModelGroupCount,
  );
}
