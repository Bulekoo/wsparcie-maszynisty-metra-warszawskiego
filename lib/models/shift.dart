import 'package:cloud_firestore/cloud_firestore.dart';

import 'user_role.dart';

enum ShiftStatus { active, ended }

extension ShiftStatusCode on ShiftStatus {
  String get code => name;

  static ShiftStatus fromCode(String? code) => ShiftStatus.values.firstWhere(
    (s) => s.code == code,
    orElse: () => ShiftStatus.active,
  );
}

class ShiftDeparture {
  final String stationName;
  final String? scheduledLabel;
  final String actualLabel;
  final int deltaSeconds;

  ShiftDeparture({
    required this.stationName,
    this.scheduledLabel,
    required this.actualLabel,
    required this.deltaSeconds,
  });

  Map<String, dynamic> toMap() => {
    'stationName': stationName,
    'scheduledLabel': scheduledLabel,
    'actualLabel': actualLabel,
    'deltaSeconds': deltaSeconds,
  };

  factory ShiftDeparture.fromMap(Map<String, dynamic> map) => ShiftDeparture(
    stationName: map['stationName'] as String? ?? '',
    scheduledLabel: map['scheduledLabel'] as String?,
    actualLabel: map['actualLabel'] as String? ?? '',
    deltaSeconds: (map['deltaSeconds'] as num?)?.toInt() ?? 0,
  );
}

class ShiftIncidentSummary {
  final String categoryLabel;
  final String severityLabel;
  final String location;
  final String description;
  final DateTime timestamp;

  ShiftIncidentSummary({
    required this.categoryLabel,
    required this.severityLabel,
    required this.location,
    required this.description,
    required this.timestamp,
  });

  Map<String, dynamic> toMap() => {
    'categoryLabel': categoryLabel,
    'severityLabel': severityLabel,
    'location': location,
    'description': description,
    'timestamp': timestamp.toIso8601String(),
  };

  factory ShiftIncidentSummary.fromMap(Map<String, dynamic> map) =>
      ShiftIncidentSummary(
        categoryLabel: map['categoryLabel'] as String? ?? '',
        severityLabel: map['severityLabel'] as String? ?? '',
        location: map['location'] as String? ?? '',
        description: map['description'] as String? ?? '',
        timestamp:
            DateTime.tryParse(map['timestamp'] as String? ?? '') ??
            DateTime.now(),
      );
}

class Shift {
  final String id;
  final String uid;
  final String driverName;
  final UserRole role;
  final int lineId;
  final String lineName;
  final String? dayTypeCode;
  final String? obiegNumber;
  final String? trainNumber;

  /// Numer służbowy zamrożony przy rozpoczęciu służby — używany do
  /// dopasowania drużyny na żywej płachcie (patrz
  /// ShiftProvider.currentTrainNumber), żeby zmiana numeru pociągu przez
  /// instruktora była widoczna od razu, bez kończenia i zaczynania służby.
  final String? serviceNumber;
  final ShiftStatus status;
  final DateTime startedAt;
  final DateTime? endedAt;
  final int? preChecklistDone;
  final int? preChecklistTotal;
  final int? postChecklistDone;
  final int? postChecklistTotal;
  final List<ShiftDeparture> departures;
  final List<ShiftIncidentSummary> incidents;

  /// Dodatkowe informacje wpisywane przez instruktora/administratora przy
  /// zakończeniu SWOJEJ służby (np. kto danego dnia wyjeżdżał na STP) — nie
  /// ma innego miejsca, gdzie ta informacja jest odnotowywana, więc trafia
  /// tu jako wolny tekst do ręcznego wykorzystania przy aktualizacji
  /// autoryzacji STP (patrz AuthorizationsEditor).
  final String? instructorNotes;

  Shift({
    required this.id,
    required this.uid,
    required this.driverName,
    required this.role,
    required this.lineId,
    required this.lineName,
    this.dayTypeCode,
    this.obiegNumber,
    this.trainNumber,
    this.serviceNumber,
    required this.status,
    required this.startedAt,
    this.endedAt,
    this.preChecklistDone,
    this.preChecklistTotal,
    this.postChecklistDone,
    this.postChecklistTotal,
    this.departures = const [],
    this.incidents = const [],
    this.instructorNotes,
  });

  factory Shift.fromMap(String id, Map<String, dynamic> map) => Shift(
    id: id,
    uid: map['uid'] as String? ?? '',
    driverName: map['driverName'] as String? ?? '',
    role: UserRoleCode.fromCode(map['role'] as String?),
    lineId: (map['lineId'] as num?)?.toInt() ?? 0,
    lineName: map['lineName'] as String? ?? '',
    dayTypeCode: map['dayTypeCode'] as String?,
    obiegNumber: map['obiegNumber'] as String?,
    trainNumber: map['trainNumber'] as String?,
    serviceNumber: map['serviceNumber'] as String?,
    status: ShiftStatusCode.fromCode(map['status'] as String?),
    startedAt: (map['startedAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
    endedAt: (map['endedAt'] as Timestamp?)?.toDate(),
    preChecklistDone: (map['preChecklistDone'] as num?)?.toInt(),
    preChecklistTotal: (map['preChecklistTotal'] as num?)?.toInt(),
    postChecklistDone: (map['postChecklistDone'] as num?)?.toInt(),
    postChecklistTotal: (map['postChecklistTotal'] as num?)?.toInt(),
    departures: ((map['departures'] as List<dynamic>?) ?? [])
        .map((d) => ShiftDeparture.fromMap(d as Map<String, dynamic>))
        .toList(),
    incidents: ((map['incidents'] as List<dynamic>?) ?? [])
        .map((i) => ShiftIncidentSummary.fromMap(i as Map<String, dynamic>))
        .toList(),
    instructorNotes: map['instructorNotes'] as String?,
  );
}
