import 'package:flutter_test/flutter_test.dart';

import 'package:maszynista_metra/utils/kinematic_leg_profile.dart';

void main() {
  const acceleration = 1.2;
  const deceleration = 1.3;
  const cruiseSpeedMps = 60.0 / 3.6;

  group('estimateKinematicLegProfile', () {
    test('trapezoid case: real shortest M1 leg (Centrum-Świętokrzyska, 562 m)', () {
      final result = estimateKinematicLegProfile(
        legDistanceMeters: 562,
        accelerationMps2: acceleration,
        decelerationMps2: deceleration,
        cruiseSpeedMps: cruiseSpeedMps,
      );
      expect(result.legDurationSeconds, closeTo(47, 1));
      expect(result.brakingZoneOnsetSeconds, closeTo(34, 1));
    });

    test('trapezoid case: real shortest M2 leg (Świętokrzyska-Nowy Świat-Uniwersytet, 550 m)', () {
      final result = estimateKinematicLegProfile(
        legDistanceMeters: 550,
        accelerationMps2: acceleration,
        decelerationMps2: deceleration,
        cruiseSpeedMps: cruiseSpeedMps,
      );
      expect(result.legDurationSeconds, closeTo(46, 1));
      expect(result.brakingZoneOnsetSeconds, closeTo(34, 1));
    });

    test('trapezoid case: a long leg spends most of its distance cruising', () {
      final result = estimateKinematicLegProfile(
        legDistanceMeters: 1500,
        accelerationMps2: acceleration,
        decelerationMps2: deceleration,
        cruiseSpeedMps: cruiseSpeedMps,
      );
      // Rozpędzanie ~13,9s + hamowanie ~12,8s = ~26,7s przy 60km/h; reszta to jazda.
      expect(result.legDurationSeconds, greaterThan(60));
      expect(result.brakingZoneOnsetSeconds, lessThan(result.legDurationSeconds));
    });

    test('triangular case: leg too short to reach cruise speed', () {
      // Suma dystansów rozpędzania+hamowania przy 60km/h to ok. 222,6 m —
      // żaden dziś istniejący odcinek tego nie łapie, ale funkcja musi to
      // obsłużyć poprawnie na przyszłość (krótsze odcinki, inne stałe).
      final result = estimateKinematicLegProfile(
        legDistanceMeters: 100,
        accelerationMps2: acceleration,
        decelerationMps2: deceleration,
        cruiseSpeedMps: cruiseSpeedMps,
      );
      expect(result.legDurationSeconds, greaterThan(0));
      expect(result.brakingZoneOnsetSeconds, greaterThan(0));
      expect(result.brakingZoneOnsetSeconds, lessThan(result.legDurationSeconds));
    });

    test('onset is never after the total duration, across a range of distances', () {
      for (final distance in [50.0, 100.0, 222.0, 223.0, 300.0, 562.0, 1500.0, 3000.0]) {
        final result = estimateKinematicLegProfile(
          legDistanceMeters: distance,
          accelerationMps2: acceleration,
          decelerationMps2: deceleration,
          cruiseSpeedMps: cruiseSpeedMps,
        );
        expect(
          result.brakingZoneOnsetSeconds,
          lessThanOrEqualTo(result.legDurationSeconds),
          reason: 'distance=$distance',
        );
      }
    });

    test('a lower cruise speed cap (restriction) lengthens the trip', () {
      final normal = estimateKinematicLegProfile(
        legDistanceMeters: 1000,
        accelerationMps2: acceleration,
        decelerationMps2: deceleration,
        cruiseSpeedMps: cruiseSpeedMps,
      );
      final restricted = estimateKinematicLegProfile(
        legDistanceMeters: 1000,
        accelerationMps2: acceleration,
        decelerationMps2: deceleration,
        cruiseSpeedMps: 40.0 / 3.6,
      );
      expect(restricted.legDurationSeconds, greaterThan(normal.legDurationSeconds));
    });
  });
}
