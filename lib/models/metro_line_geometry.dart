class MetroGeometryStation {
  final String name;
  final double lat;
  final double lon;
  final double distKm;

  MetroGeometryStation({
    required this.name,
    required this.lat,
    required this.lon,
    required this.distKm,
  });

  factory MetroGeometryStation.fromMap(Map<String, dynamic> map) =>
      MetroGeometryStation(
        name: map['name'] as String,
        lat: (map['lat'] as num).toDouble(),
        lon: (map['lon'] as num).toDouble(),
        distKm: (map['distKm'] as num).toDouble(),
      );
}

class MetroLineGeometry {
  final String line;
  final List<({double lat, double lon})> shape;
  final List<MetroGeometryStation> stations;

  MetroLineGeometry({
    required this.line,
    required this.shape,
    required this.stations,
  });

  factory MetroLineGeometry.fromMap(String line, Map<String, dynamic> map) =>
      MetroLineGeometry(
        line: line,
        shape: (map['shape'] as List)
            .map((p) => (lat: (p[0] as num).toDouble(), lon: (p[1] as num).toDouble()))
            .toList(),
        stations: (map['stations'] as List)
            .map((s) => MetroGeometryStation.fromMap(s as Map<String, dynamic>))
            .toList(),
      );
}

/// Jedyne fizyczne połączenie torowe M1-M2 — tylko służbowe, bez ruchu
/// pasażerskiego. Rysowane jako prosta linia między dwoma najbliższymi
/// stacjami: żadne publiczne źródło nie podaje rzeczywistej geometrii tego
/// łącznika (nie ma go w GTFS, bo to tor bez kursów rozkładowych).
class Z1Connector {
  final String fromLine;
  final String fromStation;
  final String toLine;
  final String toStation;

  Z1Connector({
    required this.fromLine,
    required this.fromStation,
    required this.toLine,
    required this.toStation,
  });

  factory Z1Connector.fromMap(Map<String, dynamic> map) => Z1Connector(
        fromLine: map['fromLine'] as String,
        fromStation: map['fromStation'] as String,
        toLine: map['toLine'] as String,
        toStation: map['toStation'] as String,
      );
}
