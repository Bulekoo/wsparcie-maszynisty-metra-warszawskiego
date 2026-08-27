import 'dart:math';

import '../models/metro_line_geometry.dart';

const _earthRadiusMeters = 6371000.0;

double _deg2rad(double d) => d * pi / 180;
double _rad2deg(double r) => r * 180 / pi;

/// Dystans po powierzchni Ziemi (haversine) — dokładniejszy niż uproszczony
/// rzut równoodległościowy używany do samego RYSOWANIA mapy
/// (MetroGeometryMapScreen._load): tu liczy się precyzja w metrach, bo od
/// niej zależy dopasowanie łuków (patrz [findBestMatchingSegmentEnd]).
double haversineMeters(({double lat, double lon}) a, ({double lat, double lon}) b) {
  final dLat = _deg2rad(b.lat - a.lat);
  final dLon = _deg2rad(b.lon - a.lon);
  final la1 = _deg2rad(a.lat);
  final la2 = _deg2rad(b.lat);
  final h = sin(dLat / 2) * sin(dLat / 2) + cos(la1) * cos(la2) * sin(dLon / 2) * sin(dLon / 2);
  return 2 * _earthRadiusMeters * asin(sqrt(h.clamp(0.0, 1.0)));
}

/// Namiar początkowy (0-360°, 0 = północ) od [a] do [b] po powierzchni Ziemi.
double initialBearingDeg(({double lat, double lon}) a, ({double lat, double lon}) b) {
  final la1 = _deg2rad(a.lat);
  final la2 = _deg2rad(b.lat);
  final dLon = _deg2rad(b.lon - a.lon);
  final y = sin(dLon) * cos(la2);
  final x = cos(la1) * sin(la2) - sin(la1) * cos(la2) * cos(dLon);
  var brng = _rad2deg(atan2(y, x));
  if (brng < 0) brng += 360;
  return brng;
}

/// Różnica dwóch namiarów w zakresie (-180, 180] — dodatnia = skręt w prawo
/// (zgodnie z ruchem wskazówek zegara).
double bearingDeltaDeg(double from, double to) {
  var d = to - from;
  while (d > 180) {
    d -= 360;
  }
  while (d <= -180) {
    d += 360;
  }
  return d;
}

/// Profil "namiar toru w funkcji przebytego dystansu" wyliczony raz z
/// [MetroLineGeometry.shape] — używany do dopasowania (map-matching) realnie
/// zmierzonych skrętów kompasu do konkretnego miejsca na trasie, patrz
/// [findBestMatchingSegmentEnd]. Niezależny od projekcji użytej do rysowania
/// mapy na ekranie.
class LineBearingProfile {
  /// Dystans skumulowany [m] od początku [MetroLineGeometry.shape] do
  /// każdego jego wierzchołka — ta sama długość co `shape`.
  final List<double> cumulativeDistanceMeters;

  /// Namiar KAŻDEGO odcinka (między wierzchołkiem i oraz i+1) — o jeden
  /// krótsza lista niż [cumulativeDistanceMeters].
  final List<double> segmentBearingDeg;

  LineBearingProfile({required this.cumulativeDistanceMeters, required this.segmentBearingDeg});

  double get totalDistanceMeters => cumulativeDistanceMeters.isEmpty ? 0 : cumulativeDistanceMeters.last;

  /// Namiar toru w danym miejscu (najbliższy odcinek) — null tylko gdy
  /// geometria jest pusta/zdegenerowana.
  double? bearingAt(double distanceMeters) {
    if (segmentBearingDeg.isEmpty) return null;
    final d = distanceMeters.clamp(0.0, totalDistanceMeters);
    for (var i = 0; i < segmentBearingDeg.length; i++) {
      if (d <= cumulativeDistanceMeters[i + 1]) return segmentBearingDeg[i];
    }
    return segmentBearingDeg.last;
  }
}

/// Buduje [LineBearingProfile] z geometrii linii — raz przy wczytaniu mapy,
/// nie przy każdej próbce kompasu.
LineBearingProfile buildLineBearingProfile(MetroLineGeometry geometry) {
  final shape = geometry.shape;
  final cumulative = <double>[0];
  final bearings = <double>[];
  for (var i = 1; i < shape.length; i++) {
    final segDist = haversineMeters(shape[i - 1], shape[i]);
    cumulative.add(cumulative.last + segDist);
    bearings.add(
      segDist > 0 ? initialBearingDeg(shape[i - 1], shape[i]) : (bearings.isNotEmpty ? bearings.last : 0),
    );
  }
  return LineBearingProfile(cumulativeDistanceMeters: cumulative, segmentBearingDeg: bearings);
}

/// Skumulowana (ze znakiem) zmiana namiaru toru między [from] a [to] —
/// próbkowana co [stepMeters], żeby uwzględnić łuki złożone z wielu krótkich
/// odcinków GTFS zamiast tylko pierwszego i ostatniego namiaru.
double signedBearingChange(LineBearingProfile profile, double from, double to, {double stepMeters = 5}) {
  if (to <= from) return 0;
  double sum = 0;
  double? prevBearing;
  var d = from;
  while (d <= to) {
    final b = profile.bearingAt(d);
    if (b != null && prevBearing != null) sum += bearingDeltaDeg(prevBearing, b);
    prevBearing = b;
    d += stepMeters;
  }
  return sum;
}

/// Map-matching: szuka w oknie ±[searchRadiusMeters] wokół
/// [aroundMeters] odcinka o długości [segmentLengthMeters], którego
/// skumulowana zmiana namiaru najbliżej odpowiada realnie zmierzonej
/// [observedDeltaDeg] (z kompasu) — patrz CompassService. Zwraca dystans na
/// KOŃCU najlepiej dopasowanego odcinka (czyli skorygowaną, "prawdziwą"
/// bieżącą pozycję), albo null, gdy żadne dopasowanie w oknie nie mieści się
/// w [toleranceDeg].
///
/// To pierwsza, celowo prosta wersja dopasowania — pełne przeszukanie okna
/// ze stałym krokiem, bez wag/prawdopodobieństw. Które progi (okno
/// wyszukiwania, tolerancja) sprawdzają się w praktyce, wymaga potwierdzenia
/// w realnej jeździe.
double? findBestMatchingSegmentEnd({
  required LineBearingProfile profile,
  required double aroundMeters,
  required double segmentLengthMeters,
  required double observedDeltaDeg,
  required double searchRadiusMeters,
  double toleranceDeg = 6,
  double stepMeters = 5,
}) {
  final windowStart = (aroundMeters - searchRadiusMeters).clamp(0.0, profile.totalDistanceMeters);
  final windowEnd = (aroundMeters + searchRadiusMeters).clamp(0.0, profile.totalDistanceMeters);

  double? bestEnd;
  var bestDiff = double.infinity;
  var segStart = windowStart;
  while (segStart + segmentLengthMeters <= windowEnd) {
    final segEnd = segStart + segmentLengthMeters;
    final delta = signedBearingChange(profile, segStart, segEnd, stepMeters: stepMeters);
    final diff = (delta - observedDeltaDeg).abs();
    if (diff < bestDiff) {
      bestDiff = diff;
      bestEnd = segEnd;
    }
    segStart += stepMeters;
  }
  if (bestEnd == null || bestDiff > toleranceDeg) return null;
  return bestEnd;
}
