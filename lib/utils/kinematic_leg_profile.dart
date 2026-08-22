import 'dart:math';

/// Szacuje czas przejazdu i moment rozpoczęcia hamowania na odcinku na
/// podstawie trapezowego profilu prędkości (rozpędzanie ze stałym
/// przyspieszeniem → jazda z prędkością maksymalną → hamowanie ze stałym
/// opóźnieniem) — bez żadnego rzeczywistego przejazdu referencyjnego, tylko
/// znana odległość i fizyka pojazdu. Używane jako pośredni poziom precyzji
/// między prawdziwym, nagranym profilem referencyjnym (najlepszy) a płaskim
/// czasem szlaku administratora (najgorszy, brak strefy hamowania w ogóle).
///
/// Dwa przypadki:
/// - odcinek wystarczająco długi, żeby zdążyć osiągnąć [cruiseSpeedMps]
///   (trapez) — tak jest na każdym obecnie istniejącym odcinku sieci
///   (sprawdzone dla obu najkrótszych: M1 Centrum-Świętokrzyska 562 m i M2
///   Świętokrzyska-Nowy Świat-Uniwersytet 550 m, oba > sumy dystansów
///   rozpędzania i hamowania przy 60 km/h);
/// - odcinek zbyt krótki, żeby w ogóle osiągnąć prędkość maksymalną
///   (trójkąt) — dziś nie występuje na żadnym realnym odcinku, ale
///   obsłużone poprawnie na wypadek przyszłych, krótszych odcinków albo
///   niższych stałych fizycznych.
({int legDurationSeconds, int brakingZoneOnsetSeconds}) estimateKinematicLegProfile({
  required double legDistanceMeters,
  required double accelerationMps2,
  required double decelerationMps2,
  required double cruiseSpeedMps,
}) {
  final accelDistance = (cruiseSpeedMps * cruiseSpeedMps) / (2 * accelerationMps2);
  final brakeDistance = (cruiseSpeedMps * cruiseSpeedMps) / (2 * decelerationMps2);

  if (legDistanceMeters >= accelDistance + brakeDistance) {
    final accelSeconds = cruiseSpeedMps / accelerationMps2;
    final brakeSeconds = cruiseSpeedMps / decelerationMps2;
    final cruiseDistance = legDistanceMeters - accelDistance - brakeDistance;
    final cruiseSeconds = cruiseDistance / cruiseSpeedMps;
    final onset = accelSeconds + cruiseSeconds;
    return (
      legDurationSeconds: (onset + brakeSeconds).round(),
      brakingZoneOnsetSeconds: onset.round(),
    );
  }

  // Trójkąt: nigdy nie osiąga cruiseSpeedMps, tylko rozpędza się do jakiegoś
  // szczytu i od razu hamuje. Wyliczone z warunku, że dystans rozpędzania +
  // dystans hamowania przy szczytowej prędkości równa się całej długości
  // odcinka: peak²/(2a) + peak²/(2b) = dist.
  final peakSpeed = sqrt(2 * legDistanceMeters / (1 / accelerationMps2 + 1 / decelerationMps2));
  final accelSeconds = peakSpeed / accelerationMps2;
  final brakeSeconds = peakSpeed / decelerationMps2;
  return (
    legDurationSeconds: (accelSeconds + brakeSeconds).round(),
    brakingZoneOnsetSeconds: accelSeconds.round(),
  );
}
