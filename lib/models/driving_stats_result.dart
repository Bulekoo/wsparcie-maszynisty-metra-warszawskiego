/// Statystyki kariery maszynisty wyliczone z historii jego zakończonych
/// służb — czysto wynikowy obiekt w pamięci, nigdy nie zapisywany (patrz
/// driving_stats_calculator.dart).
class DrivingStatsResult {
  final double totalKm;

  /// Suma km per linia — klucz to Shift.lineName ("M1"/"M2"), nie klucz
  /// z geometrii (który jest małymi literami).
  final Map<String, double> kmByLine;
  final int totalShifts;
  final int totalDepartures;

  /// 0–100; 0, gdy [totalDepartures] wynosi 0.
  final double onTimePercentage;
  final String? mostDrivenModelGroup;
  final int mostDrivenModelGroupCount;

  const DrivingStatsResult({
    required this.totalKm,
    required this.kmByLine,
    required this.totalShifts,
    required this.totalDepartures,
    required this.onTimePercentage,
    this.mostDrivenModelGroup,
    this.mostDrivenModelGroupCount = 0,
  });

  static const empty = DrivingStatsResult(
    totalKm: 0,
    kmByLine: {},
    totalShifts: 0,
    totalDepartures: 0,
    onTimePercentage: 0,
  );
}
