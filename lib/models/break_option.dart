/// Opcja przerwy dostępna na danej stacji — patrz break_stations.dart dla
/// tego, która stacja ma jakie opcje, i break_resume_calculator.dart dla
/// tego, jak każda z nich przekłada się na konkretny przystanek docelowy.
sealed class BreakOption {
  String get label;
}

/// Przerwa w jednostkach pół koła (pełnego okrążenia linii tam i z
/// powrotem): 1=połówka, 2=całe koło, 3=półtora koła, 4=dwa koła.
/// Nieparzyste = wracasz na tę samą stację, ale w przeciwnym kierunku;
/// parzyste = w tym samym kierunku co przed przerwą.
class KoloBreakOption extends BreakOption {
  final int halfKoloUnits;

  KoloBreakOption(this.halfKoloUnits) : assert(halfKoloUnits >= 1 && halfKoloUnits <= 4);

  @override
  String get label => switch (halfKoloUnits) {
        1 => 'Połówka',
        2 => 'Całe koło',
        3 => 'Półtora koła',
        _ => 'Dwa koła',
      };
}

/// "Szczeniak"/"godzina" — krótki objazd tylko do wskazanego (bliskiego albo
/// dalekiego) krańca linii i z powrotem, dostępny na stacjach blisko
/// krańca. Czas trwania zależy od kierunku jazdy w chwili zgłoszenia
/// przerwy (patrz break_resume_calculator.dart) — nazwa nie oznacza stałego
/// czasu, tylko konkretną trasę objazdu.
class TerminusRoundTripBreakOption extends BreakOption {
  final String terminusStationCode;
  @override
  final String label;

  TerminusRoundTripBreakOption({required this.terminusStationCode, required this.label});
}
