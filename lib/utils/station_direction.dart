import '../models/train_run.dart';

/// Numer z kodu stacji (np. "A1" -> 1, "C21" -> 21) — wspólny z
/// `traffic_situation_screen.dart`, które sortuje nim stacje tak, żeby
/// najniższy numer zawsze wypadał po lewej stronie schematu.
int stationCodeNumber(String code) {
  final match = RegExp(r'\d+').firstMatch(code);
  return match != null ? int.parse(match.group(0)!) : 0;
}

/// Tor linii wg tego samego pojęcia "rosnące/malejące numery stacji", co już
/// używa schemat "Sytuacji ruchowej" (np. dla M1: [ascending] = A1→A23,
/// [descending] = A23→A1) — nie fizyczny numer toru z infrastruktury.
enum StationTrack { ascending, descending }

/// Kierunek jazdy danego kursu na danym przystanku — porównuje numer stacji
/// przystanku z numerem NASTĘPNEGO przystanku o znanej godzinie (ten sam
/// wzorzec "znajdź kolejny realny przystanek", co w
/// PunctualityClockScreen._confirmDeparture); dla ostatniego przystanku
/// kursu porównuje z poprzednim. Zwraca null, gdy nie da się ustalić
/// (przystanek nieznaleziony, brak sąsiedniego przystanku o znanej godzinie,
/// albo dwa kolejne przystanki mają ten sam numer stacji).
StationTrack? runDirectionAtStop(TrainRun run, int stopSequence) {
  final stops = run.stopTimes;
  final currentIndex = stops.indexWhere((s) => s.sequence == stopSequence);
  if (currentIndex == -1) return null;
  final current = stops[currentIndex];

  for (var i = currentIndex + 1; i < stops.length; i++) {
    if (stops[i].scheduledSeconds == null) continue;
    final delta = stationCodeNumber(stops[i].stationCode) - stationCodeNumber(current.stationCode);
    if (delta == 0) return null;
    return delta > 0 ? StationTrack.ascending : StationTrack.descending;
  }

  for (var i = currentIndex - 1; i >= 0; i--) {
    if (stops[i].scheduledSeconds == null) continue;
    final delta = stationCodeNumber(current.stationCode) - stationCodeNumber(stops[i].stationCode);
    if (delta == 0) return null;
    return delta > 0 ? StationTrack.ascending : StationTrack.descending;
  }

  return null;
}

enum DoorSide { left, right }

/// Strona otwierania drzwi na M1 (kody stacji "A1".."A23") — fizycznie
/// ustalona dla każdej stacji, niezależnie od kierunku jazdy kursu. Null dla
/// innych linii (kody nie zaczynają się na "A") i dla nieznanych kodów.
DoorSide? doorSideForStation(String stationCode) {
  if (!stationCode.startsWith('A')) return null;
  final n = stationCodeNumber(stationCode);
  if ((n >= 1 && n <= 11) || (n >= 14 && n <= 19)) return DoorSide.left;
  if (n == 13 || (n >= 20 && n <= 23)) return DoorSide.right;
  return null;
}
