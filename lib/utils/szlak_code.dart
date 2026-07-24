import 'station_direction.dart';

/// Prefiks kodu szlaku wg linii — M1 koresponduje z kodami stacji "A", M2 z
/// "C"; szlaki idą kolejną literą: M1 -> "B", M2 -> "D".
String szlakPrefixForLine(String lineName) => lineName == 'M2' ? 'D' : 'B';

/// Kod szlaku (odcinka między dwiema sąsiednimi stacjami) wg wzoru z
/// papierowego rozkładu: numer(y) z kodu stacji między odjazdową a
/// docelową. Dla kolejnych kodów (np. A1->A2) to po prostu numer stacji
/// docelowej ("B2"). Tam, gdzie w numeracji stacji jest luka (np. M1 nie ma
/// A12 między Politechniką A11 a Centrum A13), kod obejmuje WSZYSTKIE
/// pominięte numery plus docelowy, złączone "/" (np. "B12/13") — to
/// dokładnie odwzorowuje, skąd biorą się podwójne oznaczenia szlaków na
/// papierze. Działa niezależnie od kierunku (from/to mogą być podane w
/// dowolnej kolejności).
String szlakCode({
  required String prefix,
  required String fromStationCode,
  required String toStationCode,
}) {
  final a = stationCodeNumber(fromStationCode);
  final b = stationCodeNumber(toStationCode);
  final lo = a < b ? a : b;
  final hi = a < b ? b : a;
  final numbers = [for (var n = lo + 1; n <= hi; n++) n];
  return '$prefix${numbers.join('/')}';
}
