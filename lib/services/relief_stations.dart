import '../models/relief_break.dart';

/// Konfiguracja stacji przerwowych — ZASADY.md §3, R12. Port 1:1 zasad
/// z `metro-relief-planner/src/lib/stations.ts`, nie zmieniać bez
/// aktualizacji tamtego dokumentu.

/// Długości przerw w minutach (nominalne — realny czas liczy silnik
/// z rozkładu, patrz [ReliefEngine.candidateSlots]).
const Map<BreakKind, int> kBreakDurationMin = {
  BreakKind.cala: 90,
  BreakKind.godzinka: 60,
  BreakKind.polowka: 45,
  BreakKind.szczeniak: 30,
};

class StationBreakOption {
  final BreakKind kind;

  /// null = dowolny kierunek (krańcówka).
  final List<ReliefDir>? dirs;

  const StationBreakOption(this.kind, this.dirs);
}

class StationCfg {
  final BreakStation code;
  final String name;
  final bool terminus;
  final List<StationBreakOption> options;

  const StationCfg({
    required this.code,
    required this.name,
    required this.terminus,
    required this.options,
  });
}

final Map<BreakStation, StationCfg> kStations = {
  BreakStation.a1: const StationCfg(
    code: BreakStation.a1,
    name: 'Kabaty',
    terminus: true,
    options: [StationBreakOption(BreakKind.cala, null)],
  ),
  BreakStation.a7: const StationCfg(
    code: BreakStation.a7,
    name: 'Wilanowska',
    terminus: false,
    options: [
      StationBreakOption(BreakKind.cala, [ReliefDir.kabaty, ReliefDir.mlociny]),
      StationBreakOption(BreakKind.godzinka, [ReliefDir.mlociny]),
      StationBreakOption(BreakKind.szczeniak, [ReliefDir.kabaty]),
    ],
  ),
  BreakStation.a11: const StationCfg(
    code: BreakStation.a11,
    name: 'Politechnika',
    terminus: false,
    options: [
      StationBreakOption(BreakKind.cala, [ReliefDir.kabaty, ReliefDir.mlociny]),
      StationBreakOption(BreakKind.polowka, [ReliefDir.kabaty, ReliefDir.mlociny]),
    ],
  ),
  BreakStation.a18: const StationCfg(
    code: BreakStation.a18,
    name: 'Plac Wilsona',
    terminus: false,
    options: [
      StationBreakOption(BreakKind.cala, [ReliefDir.kabaty, ReliefDir.mlociny]),
      StationBreakOption(BreakKind.godzinka, [ReliefDir.kabaty]),
      StationBreakOption(BreakKind.szczeniak, [ReliefDir.mlociny]),
    ],
  ),
  BreakStation.a23: const StationCfg(
    code: BreakStation.a23,
    name: 'Młociny',
    terminus: true,
    options: [StationBreakOption(BreakKind.cala, null)],
  ),
};

bool stationSupports(BreakStation station, BreakKind kind, ReliefDir dir) {
  final cfg = kStations[station]!;
  return cfg.options.any((o) => o.kind == kind && (o.dirs == null || o.dirs!.contains(dir)));
}
