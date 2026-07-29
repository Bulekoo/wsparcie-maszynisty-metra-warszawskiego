import 'package:cloud_firestore/cloud_firestore.dart';

enum LineClosureStatus { active, cleared }

extension LineClosureStatusCode on LineClosureStatus {
  String get code => name;

  static LineClosureStatus fromCode(String? code) => LineClosureStatus.values
      .firstWhere((s) => s.code == code, orElse: () => LineClosureStatus.active);
}

/// Zamknięty odcinek linii (np. wypadek z pasażerem dzielący ruch na dwie
/// pętle) — osobny byt od [LineSpeedRestriction], bo blokuje ruch w OBU
/// kierunkach (nie ma [StationTrack]) i może obejmować więcej niż jeden
/// szlak (wiele stacji pomiędzy [fromStationCode] a [toStationCode]), więc
/// zwarta etykieta "Szlak BXX" z szlak_code.dart się tu nie sprawdza —
/// wyświetlanie korzysta wprost z kodów/nazw stacji granicznych. Zgłasza
/// WYŁĄCZNIE instruktor/administrator (patrz firestore.rules) — w
/// odróżnieniu od ograniczeń prędkości nie ma tu stanu "oczekuje na
/// potwierdzenie".
class LineClosure {
  final String id;
  final String line;
  final String fromStationCode;
  final String toStationCode;
  final String reason;
  final String createdByUid;
  final String createdByName;
  final DateTime createdAt;
  final LineClosureStatus status;
  final String? clearedByUid;
  final String? clearedByName;
  final DateTime? clearedAt;

  const LineClosure({
    required this.id,
    required this.line,
    required this.fromStationCode,
    required this.toStationCode,
    this.reason = '',
    required this.createdByUid,
    required this.createdByName,
    required this.createdAt,
    this.status = LineClosureStatus.active,
    this.clearedByUid,
    this.clearedByName,
    this.clearedAt,
  });

  Map<String, dynamic> toFirestore() => {
    'line': line,
    'fromStationCode': fromStationCode,
    'toStationCode': toStationCode,
    'reason': reason,
    'createdByUid': createdByUid,
    'createdByName': createdByName,
    'createdAt': Timestamp.fromDate(createdAt),
    'status': status.code,
    if (clearedByUid != null) 'clearedByUid': clearedByUid,
    if (clearedByName != null) 'clearedByName': clearedByName,
    if (clearedAt != null) 'clearedAt': Timestamp.fromDate(clearedAt!),
  };

  factory LineClosure.fromFirestore(String id, Map<String, dynamic> data) =>
      LineClosure(
        id: id,
        line: data['line'] as String? ?? '',
        fromStationCode: data['fromStationCode'] as String? ?? '',
        toStationCode: data['toStationCode'] as String? ?? '',
        reason: data['reason'] as String? ?? '',
        createdByUid: data['createdByUid'] as String? ?? '',
        createdByName: data['createdByName'] as String? ?? '',
        createdAt: (data['createdAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
        status: LineClosureStatusCode.fromCode(data['status'] as String?),
        clearedByUid: data['clearedByUid'] as String?,
        clearedByName: data['clearedByName'] as String?,
        clearedAt: (data['clearedAt'] as Timestamp?)?.toDate(),
      );
}
