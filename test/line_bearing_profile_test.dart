import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/metro_line_geometry.dart';
import 'package:maszynista_metra/services/compass_service.dart';
import 'package:maszynista_metra/utils/line_bearing_profile.dart';

/// ~100 m na północ przy szerokości Warszawy (1 stopień szer. ≈ 111,32 km).
const _stepNorthDeg = 100 / 111320;

/// ~100 m na wschód przy szer. 52° (1 stopień dł. ≈ 111,32 km × cos 52° ≈ 68,5 km).
const _stepEastDeg = 100 / 68500;

MetroLineGeometry _geometry(List<({double lat, double lon})> shape) => MetroLineGeometry(
      line: 'test',
      shape: shape,
      stations: const [],
    );

/// Prosty tor: [straightBefore] odcinków na północ, zakręt o 90° w prawo,
/// potem [straightAfter] odcinków na wschód — każdy odcinek ~100 m.
MetroLineGeometry _rightAngleAt({required int straightBefore, required int straightAfter}) {
  const startLat = 52.0;
  const startLon = 21.0;
  final shape = <({double lat, double lon})>[];
  for (var i = 0; i <= straightBefore; i++) {
    shape.add((lat: startLat + i * _stepNorthDeg, lon: startLon));
  }
  final cornerLat = startLat + straightBefore * _stepNorthDeg;
  for (var i = 1; i <= straightAfter; i++) {
    shape.add((lat: cornerLat, lon: startLon + i * _stepEastDeg));
  }
  return _geometry(shape);
}

void main() {
  group('initialBearingDeg', () {
    const origin = (lat: 52.0, lon: 21.0);

    test('kierunki główne', () {
      expect(initialBearingDeg(origin, (lat: 52.01, lon: 21.0)), closeTo(0, 0.5));
      expect(initialBearingDeg(origin, (lat: 52.0, lon: 21.01)), closeTo(90, 0.5));
      expect(initialBearingDeg(origin, (lat: 51.99, lon: 21.0)), closeTo(180, 0.5));
      expect(initialBearingDeg(origin, (lat: 52.0, lon: 20.99)), closeTo(270, 0.5));
    });

    test('zawsze w zakresie 0-360', () {
      final b = initialBearingDeg(origin, (lat: 51.99, lon: 20.99));
      expect(b, greaterThanOrEqualTo(0));
      expect(b, lessThan(360));
    });
  });

  group('haversineMeters', () {
    test('~100 m na północ', () {
      final d = haversineMeters((lat: 52.0, lon: 21.0), (lat: 52.0 + _stepNorthDeg, lon: 21.0));
      expect(d, closeTo(100, 1));
    });

    test('ten sam punkt to zero', () {
      expect(haversineMeters((lat: 52.0, lon: 21.0), (lat: 52.0, lon: 21.0)), closeTo(0, 0.001));
    });
  });

  group('bearingDeltaDeg', () {
    test('skręt w prawo jest dodatni, w lewo ujemny', () {
      expect(bearingDeltaDeg(10, 40), closeTo(30, 0.001));
      expect(bearingDeltaDeg(40, 10), closeTo(-30, 0.001));
    });

    test('liczy przez północ krótszą stroną, nie naokoło', () {
      expect(bearingDeltaDeg(350, 10), closeTo(20, 0.001));
      expect(bearingDeltaDeg(10, 350), closeTo(-20, 0.001));
    });
  });

  group('buildLineBearingProfile', () {
    test('dystanse skumulowane i namiary odcinków', () {
      final profile = buildLineBearingProfile(_rightAngleAt(straightBefore: 3, straightAfter: 3));

      // 6 odcinków po ~100 m.
      expect(profile.segmentBearingDeg.length, 6);
      expect(profile.cumulativeDistanceMeters.length, 7);
      expect(profile.totalDistanceMeters, closeTo(600, 5));

      // Pierwsze trzy na północ, ostatnie trzy na wschód.
      expect(profile.bearingAt(50), closeTo(0, 0.5));
      expect(profile.bearingAt(250), closeTo(0, 0.5));
      expect(profile.bearingAt(350), closeTo(90, 0.5));
      expect(profile.bearingAt(550), closeTo(90, 0.5));
    });

    test('pusty/zdegenerowany kształt nie wywala się', () {
      final empty = buildLineBearingProfile(_geometry(const []));
      expect(empty.totalDistanceMeters, 0);
      expect(empty.bearingAt(0), isNull);
    });
  });

  group('signedBearingChange', () {
    test('prosty odcinek nie zmienia namiaru', () {
      final profile = buildLineBearingProfile(_rightAngleAt(straightBefore: 5, straightAfter: 5));
      expect(signedBearingChange(profile, 50, 250), closeTo(0, 1));
    });

    test('zakręt w prawo daje ~+90 stopni', () {
      final profile = buildLineBearingProfile(_rightAngleAt(straightBefore: 5, straightAfter: 5));
      // Zakręt jest na 500 m; okno musi go obejmować.
      expect(signedBearingChange(profile, 400, 600), closeTo(90, 2));
    });

    test('odwrócone granice dają zero, a nie ujemną sumę', () {
      final profile = buildLineBearingProfile(_rightAngleAt(straightBefore: 5, straightAfter: 5));
      expect(signedBearingChange(profile, 600, 400), 0);
    });
  });

  group('findBestMatchingSegmentEnd', () {
    late LineBearingProfile profile;

    setUp(() {
      // Zakręt 90° w prawo na 500. metrze, 1 km toru w sumie.
      profile = buildLineBearingProfile(_rightAngleAt(straightBefore: 5, straightAfter: 5));
    });

    test('znajduje zaplanowany zakręt i zwraca pozycję tuż za nim', () {
      final matched = findBestMatchingSegmentEnd(
        profile: profile,
        aroundMeters: 480, // dead reckoning zgubił się o ~70 m
        segmentLengthMeters: 100,
        observedDeltaDeg: 90,
        searchRadiusMeters: 200,
      );

      expect(matched, isNotNull);
      // Koniec dopasowanego odcinka musi wypaść NA zakręcie (500 m) albo tuż
      // za nim — czyli korekta stawia pozycję w okolicy zakrętu, a nie w
      // przypadkowym miejscu okna wyszukiwania (które sięga tu 280-680 m).
      expect(matched!, greaterThanOrEqualTo(495));
      expect(matched, lessThan(620));
    });

    test('prosty tor NIE dopasowuje się do realnego odczytu zakrętu', () {
      // Kluczowa własność bezpieczeństwa: CompassService zgłasza zakręt
      // dopiero od curveThresholdDeg, a tolerancja dopasowania jest od niej
      // MNIEJSZA — dzięki temu prosty odcinek (zmiana ~0°) nigdy nie może
      // udawać zakrętu i przestawić pozycji w losowe miejsce. Gdyby ktoś
      // kiedyś obniżył próg albo podniósł tolerancję tak, że próg <=
      // tolerancja, ten test ma zapalić się na czerwono.
      expect(CompassService.curveThresholdDeg, greaterThan(6.0));

      final matched = findBestMatchingSegmentEnd(
        profile: profile,
        aroundMeters: 150, // dobrze w środku prostego odcinka
        segmentLengthMeters: 100,
        observedDeltaDeg: CompassService.curveThresholdDeg,
        searchRadiusMeters: 120, // okno nie sięga zakrętu na 500 m
        toleranceDeg: 6,
      );

      expect(matched, isNull);
    });

    test('brak dopasowania, gdy zmierzony zakręt nie pasuje do niczego w oknie', () {
      final matched = findBestMatchingSegmentEnd(
        profile: profile,
        aroundMeters: 500,
        segmentLengthMeters: 100,
        observedDeltaDeg: -90, // przeciwny znak niż realny zakręt
        searchRadiusMeters: 200,
      );

      expect(matched, isNull);
    });

    test('okno przycięte do granic trasy nie wychodzi poza tor', () {
      final matched = findBestMatchingSegmentEnd(
        profile: profile,
        aroundMeters: 20,
        segmentLengthMeters: 100,
        observedDeltaDeg: 0,
        searchRadiusMeters: 500,
      );

      if (matched != null) {
        expect(matched, lessThanOrEqualTo(profile.totalDistanceMeters));
        expect(matched, greaterThanOrEqualTo(0));
      }
    });
  });
}
