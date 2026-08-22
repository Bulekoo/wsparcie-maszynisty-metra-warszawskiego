import '../models/line_speed_restriction.dart';
import 'station_direction.dart';

/// Czy [restriction] dotyczy odcinka między [fromStationCode] i
/// [toStationCode] (dowolna kolejność — ograniczenie samo nie wie, w którą
/// stronę jedzie akurat ten kurs) na torze [track]. Wydzielone z
/// PunctualityClockScreen._checkUpcomingRestriction (które tym predykatem
/// filtruje pętlę po WSZYSTKICH aktywnych ograniczeniach, żeby powiadomić o
/// każdym pasującym), żeby ten sam, jednokrotnie przetestowany warunek mógł
/// zasilić też model kinematyczny (patrz kinematic_leg_profile.dart), który
/// z kolei potrzebuje NAJNIŻSZEJ dopuszczalnej prędkości spośród pasujących.
bool restrictionMatchesLeg({
  required LineSpeedRestriction restriction,
  required String fromStationCode,
  required String toStationCode,
  required StationTrack? track,
}) {
  final matchesSegment =
      (restriction.fromStationCode == fromStationCode && restriction.toStationCode == toStationCode) ||
      (restriction.fromStationCode == toStationCode && restriction.toStationCode == fromStationCode);
  if (!matchesSegment) return false;
  if (track != null && restriction.track != track) return false;
  return true;
}

/// Najniższa dopuszczalna prędkość (km/h) spośród ograniczeń pasujących do
/// tego odcinka, albo null gdy żadne nie pasuje — ograniczenia tylko
/// OBNIŻAJĄ prędkość względem domyślnej (nigdy nie podwyższają), więc branie
/// minimum jest zawsze bezpieczne.
int? lowestRestrictedSpeedKmhForLeg({
  required List<LineSpeedRestriction> restrictions,
  required String fromStationCode,
  required String toStationCode,
  required StationTrack? track,
}) {
  int? lowest;
  for (final restriction in restrictions) {
    if (!restrictionMatchesLeg(
      restriction: restriction,
      fromStationCode: fromStationCode,
      toStationCode: toStationCode,
      track: track,
    )) {
      continue;
    }
    if (lowest == null || restriction.speedKmh < lowest) lowest = restriction.speedKmh;
  }
  return lowest;
}
