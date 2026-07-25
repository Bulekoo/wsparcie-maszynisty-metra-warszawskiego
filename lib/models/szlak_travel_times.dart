/// Skonfigurowane przez administratora czasy przejazdu (w sekundach) między
/// sąsiednimi stacjami danej linii — używane do dynamicznego czasu blokady
/// ponownego auto-wykrycia odjazdu (patrz MotionDetectionService.cooldown),
/// zamiast jednej sztywnej wartości dla każdego szlaku.
///
/// Klucz [secondsByFromStationCode] to kod stacji o NIŻSZYM numerze z pary
/// sąsiednich stacji (patrz stationCodeNumber w station_direction.dart) —
/// jedna wartość obowiązuje w obie strony, nie osobno dla każdego kierunku.
class SzlakTravelTimes {
  final String line;
  final Map<String, int> secondsByFromStationCode;

  const SzlakTravelTimes({required this.line, this.secondsByFromStationCode = const {}});

  int? secondsFrom(String canonicalFromStationCode) => secondsByFromStationCode[canonicalFromStationCode];

  Map<String, dynamic> toMap() => {'secondsByFromStationCode': secondsByFromStationCode};

  factory SzlakTravelTimes.fromMap(String line, Map<String, dynamic>? map) {
    final raw = (map?['secondsByFromStationCode'] as Map?) ?? {};
    return SzlakTravelTimes(
      line: line,
      secondsByFromStationCode: raw.map((k, v) => MapEntry(k as String, v as int)),
    );
  }
}
