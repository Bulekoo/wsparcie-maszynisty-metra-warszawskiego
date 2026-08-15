import 'package:cloud_firestore/cloud_firestore.dart';

/// Profil wzorcowy jednego odcinka (stacja->stacja) na danej linii,
/// wyprowadzony RAZ przez administratora z realnie odbytego, spokojnego
/// przejazdu (patrz reference_profile_extraction.dart, promowanie z raportu
/// ze służby) i używany przez wszystkich maszynistów jako 3. metoda
/// auto-wykrywania (patrz AutoDetectMethod.referenceTrace).
///
/// Celowo NIE przechowuje surowego przebiegu przyspieszenia — cała analiza
/// krzywej dzieje się raz, lokalnie, w momencie promowania; tu trafiają tylko
/// wyprowadzone z niej liczby, więc nie ma tu ryzyka przekroczenia limitu
/// rozmiaru dokumentu Firestore (w przeciwieństwie do shift_motion_samples,
/// które musi rozrzedzać dane właśnie dlatego, że przechowuje pełny przebieg).
class LineReferenceProfile {
  final String line;
  final String fromStationCode;
  final String toStationCode;
  final int legDurationSeconds;
  final int brakingZoneOnsetSeconds;
  final DateTime recordedAt;
  final String recordedByUid;
  final String recordedByName;

  LineReferenceProfile({
    required this.line,
    required this.fromStationCode,
    required this.toStationCode,
    required this.legDurationSeconds,
    required this.brakingZoneOnsetSeconds,
    required this.recordedAt,
    required this.recordedByUid,
    required this.recordedByName,
  });

  static String docIdFor(String line, String fromStationCode, String toStationCode) =>
      '${line}_${fromStationCode}_$toStationCode';

  String get docId => docIdFor(line, fromStationCode, toStationCode);

  Map<String, dynamic> toFirestore() => {
        'line': line,
        'fromStationCode': fromStationCode,
        'toStationCode': toStationCode,
        'legDurationSeconds': legDurationSeconds,
        'brakingZoneOnsetSeconds': brakingZoneOnsetSeconds,
        'recordedAt': Timestamp.fromDate(recordedAt),
        'recordedByUid': recordedByUid,
        'recordedByName': recordedByName,
      };

  factory LineReferenceProfile.fromFirestore(Map<String, dynamic> data) => LineReferenceProfile(
        line: data['line'] as String,
        fromStationCode: data['fromStationCode'] as String,
        toStationCode: data['toStationCode'] as String,
        legDurationSeconds: (data['legDurationSeconds'] as num).toInt(),
        brakingZoneOnsetSeconds: (data['brakingZoneOnsetSeconds'] as num).toInt(),
        recordedAt: (data['recordedAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
        recordedByUid: data['recordedByUid'] as String? ?? '',
        recordedByName: data['recordedByName'] as String? ?? '',
      );
}
