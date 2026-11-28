import 'package:cloud_firestore/cloud_firestore.dart';

import 'capability.dart';
import 'staff_position.dart';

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

/// „Jako kto dziś" — spośród czego dana osoba wybiera przy rozpoczynaniu
/// służby (StartShiftScreen). Pierwsza pozycja to wybór domyślny: własne
/// stanowisko; lista jednoelementowa oznacza brak wyboru.
///
/// To jedyne miejsce w aplikacji, które świadomie patrzy na STANOWISKO, a
/// nie tylko na uprawnienie — bo pytanie nie brzmi „czy wolno", tylko „jaka
/// to dziś służba":
///  * stanowisko jeżdżące z urzędu (maszynista, starszy maszynista) po
///    prostu jedzie — nie ma czego wybierać;
///  * każde inne stanowisko z uprawnieniem do jazdy (instruktor, inspektor,
///    mistrz płacht…) bywa danego dnia maszynistą, więc wybiera między
///    pełnieniem swojej funkcji (bez jazdy) a jazdą jako maszynista;
///  * administrator aplikacji może dodatkowo wybrać „instruktor" — musi móc
///    przetestować ścieżkę bez jazdy także wtedy, gdy jego własne stanowisko
///    jest jeżdżące (dawniej służyła do tego pozycja „administrator").
List<StaffPosition> shiftRoleChoices(UserAccess access) {
  final own = access.position;
  return [
    own,
    if (!own.isDriver && access.can(Capability.drive)) StaffPosition.maszynista,
    if (access.isAdmin && own != StaffPosition.instruktor) StaffPosition.instruktor,
  ];
}

class Shift {
  final String id;
  final String uid;
  final String driverName;

  /// Jako kto pełniona była TA służba (patrz [shiftRoleChoices]) — nie musi
  /// to być stanowisko z konta: instruktor jadący danego dnia w zastępstwie
  /// ma tu [StaffPosition.maszynista]. W Firestore to pole `role` z kodem
  /// stanowiska ([StaffPositionInfo.code]); kody `maszynista` i
  /// `starszy_maszynista` oznaczają jazdę i to po nich Cloud Function
  /// extendAuthorizationOnShiftStart przedłuża autoryzacje.
  final StaffPosition role;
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

  /// Dodatkowe informacje wpisywane przy zakończeniu SWOJEJ służby przez
  /// osobę zarządzającą autoryzacjami (Capability.manageAuthorizations —
  /// np. kto danego dnia wyjeżdżał na STP) — nie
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

  /// Służba za nastawnikiem: wymaga checklist, obiegu i pociągu, liczy się
  /// do ważności autoryzacji. Pytamy o to zamiast porównywać [role] z
  /// konkretnymi stanowiskami, żeby definicja „jazdy" była w jednym miejscu
  /// ([StaffPositionInfo.isDriver]).
  bool get isDriverShift => role.isDriver;

  /// Kod z pola `shifts.role` → stanowisko, jako które pełniono służbę.
  ///
  /// Dawne dokumenty mogą mieć tu `administrator`: przed wprowadzeniem
  /// stanowisk administrator zaczynał służbę domyślnie „jako administrator"
  /// — testowo, bez jazdy, tą samą ścieżką co instruktor. Takiego stanowiska
  /// już nie ma, a zwykły fallback nieznanego kodu to maszynista, czyli
  /// JAZDA — stare testowe służby zaczęłyby wyglądać jak przejechane zmiany
  /// (checklista po jeździe przy kończeniu, statystyki). Dlatego czytamy je
  /// jako instruktora: bez jazdy, dokładnie tak, jak były pełnione.
  static StaffPosition roleFromCode(String? code) => code == kLegacyAdminRole
      ? StaffPosition.instruktor
      : StaffPositionInfo.fromCode(code);

  factory Shift.fromMap(String id, Map<String, dynamic> map) => Shift(
    id: id,
    uid: map['uid'] as String? ?? '',
    driverName: map['driverName'] as String? ?? '',
    role: roleFromCode(map['role'] as String?),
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
