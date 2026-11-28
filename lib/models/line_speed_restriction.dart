import 'package:cloud_firestore/cloud_firestore.dart';

import '../utils/station_direction.dart';
import '../utils/szlak_code.dart';
import 'capability.dart';

enum RestrictionStatus { pending, confirmed, rejected, cleared }

extension RestrictionStatusCode on RestrictionStatus {
  String get code => name;

  static RestrictionStatus fromCode(String? code) =>
      RestrictionStatus.values.firstWhere(
        (s) => s.code == code,
        orElse: () => RestrictionStatus.pending,
      );
}

/// Status, z jakim NOWE zgłoszenie ograniczenia wchodzi do bazy: od razu
/// aktywne, gdy zgłaszający sam zarządza ruchem ([Capability.manageTraffic]),
/// a w każdym innym przypadku — oczekujące na potwierdzenie.
///
/// Musi dawać dokładnie to, co wymuszają firestore.rules przy `create`
/// (`confirmed` wyłącznie z `manage_traffic`, inaczej `pending`): reguły nie
/// ufają klientowi, więc rozjazd w którąkolwiek stronę kończy się odrzuconym
/// zapisem, a nie "trochę innym statusem". Dlatego to jedna funkcja pytająca
/// o uprawnienie, a nie warunek na stanowisko rozsiany po ekranach.
///
/// Brak zalogowanego użytkownika ([access] == null) → `pending`, czyli
/// najmniej uprawnień.
RestrictionStatus initialRestrictionStatusFor(UserAccess? access) =>
    (access?.can(Capability.manageTraffic) ?? false)
        ? RestrictionStatus.confirmed
        : RestrictionStatus.pending;

/// Zgłoszone ograniczenie prędkości na szlaku — osobny byt od Incident, bo
/// ma własny obieg zatwierdzania (zgłaszający z uprawnieniem "zarządzanie
/// ruchem": od razu aktywne; każdy inny: czeka na potwierdzenie — patrz
/// [initialRestrictionStatusFor] i firestore.rules), własną powierzchnię
/// wyświetlania (baner na ekranie głównym) i własne powiadomienie o
/// zbliżaniu się (zegar punktualności).
class LineSpeedRestriction {
  final String id;
  final String line;
  final String fromStationCode;
  final String toStationCode;

  /// Wyliczony RAZ przy zgłoszeniu (patrz [buildSegmentCode]) i zapisany —
  /// nie trzeba doczytywać listy stacji, żeby wyświetlić np. "Szlak B9".
  final String segmentCode;
  final StationTrack track;
  final int speedKmh;
  final String reason;
  final String reportedByUid;
  final String reportedByName;

  /// Kod stanowiska zgłaszającego (StaffPosition.code) w chwili zgłoszenia.
  /// Nazwa pola została sprzed stanowisk ("rola"), bo to klucz w Firestore —
  /// kody maszynisty, starszego maszynisty i instruktora są te same co
  /// dawniej, więc stare dokumenty czytają się bez zmian. Wyłącznie
  /// informacyjne: o statusie zgłoszenia decyduje uprawnienie, nie to pole.
  final String reportedByRole;
  final RestrictionStatus status;
  final String? confirmedByUid;
  final String? confirmedByName;
  final DateTime? confirmedAt;
  final DateTime createdAt;
  final String? clearedByUid;
  final String? clearedByName;
  final DateTime? clearedAt;

  const LineSpeedRestriction({
    required this.id,
    required this.line,
    required this.fromStationCode,
    required this.toStationCode,
    required this.segmentCode,
    required this.track,
    required this.speedKmh,
    this.reason = '',
    required this.reportedByUid,
    required this.reportedByName,
    required this.reportedByRole,
    this.status = RestrictionStatus.pending,
    this.confirmedByUid,
    this.confirmedByName,
    this.confirmedAt,
    required this.createdAt,
    this.clearedByUid,
    this.clearedByName,
    this.clearedAt,
  });

  String get trackLabel => track == StationTrack.ascending ? 'Tor 1' : 'Tor 2';

  Map<String, dynamic> toFirestore() => {
    'line': line,
    'fromStationCode': fromStationCode,
    'toStationCode': toStationCode,
    'segmentCode': segmentCode,
    'track': track.name,
    'speedKmh': speedKmh,
    'reason': reason,
    'reportedByUid': reportedByUid,
    'reportedByName': reportedByName,
    'reportedByRole': reportedByRole,
    'status': status.code,
    if (confirmedByUid != null) 'confirmedByUid': confirmedByUid,
    if (confirmedByName != null) 'confirmedByName': confirmedByName,
    if (confirmedAt != null) 'confirmedAt': Timestamp.fromDate(confirmedAt!),
    'createdAt': Timestamp.fromDate(createdAt),
    if (clearedByUid != null) 'clearedByUid': clearedByUid,
    if (clearedByName != null) 'clearedByName': clearedByName,
    if (clearedAt != null) 'clearedAt': Timestamp.fromDate(clearedAt!),
  };

  factory LineSpeedRestriction.fromFirestore(
    String id,
    Map<String, dynamic> data,
  ) => LineSpeedRestriction(
    id: id,
    line: data['line'] as String? ?? '',
    fromStationCode: data['fromStationCode'] as String? ?? '',
    toStationCode: data['toStationCode'] as String? ?? '',
    segmentCode: data['segmentCode'] as String? ?? '',
    track: data['track'] == 'descending'
        ? StationTrack.descending
        : StationTrack.ascending,
    speedKmh: (data['speedKmh'] as num?)?.toInt() ?? 0,
    reason: data['reason'] as String? ?? '',
    reportedByUid: data['reportedByUid'] as String? ?? '',
    reportedByName: data['reportedByName'] as String? ?? '',
    reportedByRole: data['reportedByRole'] as String? ?? '',
    status: RestrictionStatusCode.fromCode(data['status'] as String?),
    confirmedByUid: data['confirmedByUid'] as String?,
    confirmedByName: data['confirmedByName'] as String?,
    confirmedAt: (data['confirmedAt'] as Timestamp?)?.toDate(),
    createdAt: (data['createdAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
    clearedByUid: data['clearedByUid'] as String?,
    clearedByName: data['clearedByName'] as String?,
    clearedAt: (data['clearedAt'] as Timestamp?)?.toDate(),
  );

  static String buildSegmentCode(
    String line,
    String fromStationCode,
    String toStationCode,
  ) => szlakCode(
    prefix: szlakPrefixForLine(line),
    fromStationCode: fromStationCode,
    toStationCode: toStationCode,
  );
}
