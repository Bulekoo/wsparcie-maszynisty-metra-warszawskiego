import '../models/break_option.dart';

/// Stacje, na których w ogóle da się zgłosić przerwę, oraz jakie opcje są
/// tam dostępne — potwierdzone wprost z maszynistą, nie wyprowadzone z
/// geometrii linii. Krańcowe stacje (A1/A23, C4/C21) mają tylko warianty
/// całokołowe, bo "połówka" wysłałaby na DRUGI kraniec, co nie jest realną
/// opcją "wróć tu, gdzie jesteś". Celowo osobny plik/mapa od
/// relief_stations.dart (patrz komentarz tam) — to inne narzędzie
/// (dyspozytorskie planowanie z góry, stałe czasy w minutach), nie to samo
/// zjawisko co "koła" liczone z realnego rozkładu/obiegu.
class BreakStationConfig {
  final bool isRare;
  final List<BreakOption> options;

  BreakStationConfig({this.isRare = false, required this.options});
}

final _standardOptions = [
  KoloBreakOption(1),
  KoloBreakOption(2),
  KoloBreakOption(3),
  KoloBreakOption(4),
];

final _terminusOnlyOptions = [KoloBreakOption(2), KoloBreakOption(4)];

List<BreakOption> _nearTerminusOptions({
  required String nearCode,
  required String farCode,
}) => [
      TerminusRoundTripBreakOption(terminusStationCode: nearCode, label: 'Szczeniak'),
      TerminusRoundTripBreakOption(terminusStationCode: farCode, label: 'Godzina'),
      KoloBreakOption(2),
      KoloBreakOption(4),
    ];

final Map<String, Map<String, BreakStationConfig>> kBreakStationsByLine = {
  'M1': {
    'A1': BreakStationConfig(options: _terminusOnlyOptions), // Kabaty
    'A7': BreakStationConfig(
      options: _nearTerminusOptions(nearCode: 'A1', farCode: 'A23'),
    ), // Wilanowska — blisko Kabat
    'A11': BreakStationConfig(options: _standardOptions), // Politechnika
    'A13': BreakStationConfig(isRare: true, options: _standardOptions), // Centrum
    'A18': BreakStationConfig(
      options: _nearTerminusOptions(nearCode: 'A23', farCode: 'A1'),
    ), // Plac Wilsona — blisko Młocin
    'A23': BreakStationConfig(options: _terminusOnlyOptions), // Młociny
  },
  'M2': {
    'C4': BreakStationConfig(options: _terminusOnlyOptions), // Bemowo
    'C6': BreakStationConfig(
      options: _nearTerminusOptions(nearCode: 'C4', farCode: 'C21'),
    ), // Księcia Janusza — blisko Bemowa
    'C9': BreakStationConfig(options: _standardOptions), // Rondo Daszyńskiego
    'C14': BreakStationConfig(options: _standardOptions), // Stadion Narodowy
    'C15': BreakStationConfig(options: _standardOptions), // Dworzec Wileński
    'C19': BreakStationConfig(
      options: _nearTerminusOptions(nearCode: 'C21', farCode: 'C4'),
    ), // Trocka — blisko Bródna
    'C21': BreakStationConfig(options: _terminusOnlyOptions), // Bródno
  },
};

/// Opcje przerwy dostępne na danej stacji, albo pusta lista, gdy przerwa nie
/// jest tam w ogóle dostępna.
List<BreakOption> breakOptionsFor(String lineName, String stationCode) =>
    kBreakStationsByLine[lineName]?[stationCode]?.options ?? const [];

bool isRareBreakStation(String lineName, String stationCode) =>
    kBreakStationsByLine[lineName]?[stationCode]?.isRare ?? false;
