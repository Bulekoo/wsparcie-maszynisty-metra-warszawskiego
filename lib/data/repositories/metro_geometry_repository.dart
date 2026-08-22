import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import '../../models/metro_line_geometry.dart';

/// Geometria tras M1/M2 (kształt trasy i stacje z odległościami skumulowanymi)
/// wczytywana z assets/metro_geometry/line_geometry.json — dane statyczne
/// wyprowadzone z publicznego feedu GTFS ZTM Warszawa, więc trzymane w
/// pamięci po pierwszym wczytaniu, tak samo jak assets/fleet.json.
class MetroGeometryRepository {
  static Map<String, MetroLineGeometry>? _lines;
  static Z1Connector? _z1Connector;

  Future<MetroLineGeometry> getLine(String line) async {
    await _ensureLoaded();
    return _lines![line]!;
  }

  Future<Z1Connector> getZ1Connector() async {
    await _ensureLoaded();
    return _z1Connector!;
  }

  static Future<void> _ensureLoaded() async {
    if (_lines != null) return;
    final raw = await rootBundle.loadString('assets/metro_geometry/line_geometry.json');
    final data = json.decode(raw) as Map<String, dynamic>;
    final linesMap = data['lines'] as Map<String, dynamic>;
    _lines = linesMap.map(
      (line, value) => MapEntry(
        line,
        MetroLineGeometry.fromMap(line, value as Map<String, dynamic>),
      ),
    );
    _z1Connector = Z1Connector.fromMap(data['z1Connector'] as Map<String, dynamic>);
  }
}
