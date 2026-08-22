import '../models/metro_line_geometry.dart';

/// Odległość w metrach między dwiema stacjami na podanej linii, z realnej
/// geometrii toru (patrz MetroGeometryRepository) — dopasowanie po NAZWIE
/// stacji, bo dane geometrii (z GTFS) nie znają wewnętrznych kodów stacji
/// tej aplikacji (np. "A13"), tylko nazwy. Ten sam wzorzec dopasowania po
/// nazwie już stosuje reference_profile_extraction.dart. Zwraca null, gdy
/// któraś nazwa nie występuje na tej linii (np. literówka w danych
/// rozkładowych albo odcinek spoza M1/M2).
double? legDistanceMeters({
  required MetroLineGeometry geometry,
  required String fromName,
  required String toName,
}) {
  double? distKmFor(String name) {
    for (final station in geometry.stations) {
      if (station.name == name) return station.distKm;
    }
    return null;
  }

  final fromKm = distKmFor(fromName);
  final toKm = distKmFor(toName);
  if (fromKm == null || toKm == null) return null;
  return (toKm - fromKm).abs() * 1000;
}
