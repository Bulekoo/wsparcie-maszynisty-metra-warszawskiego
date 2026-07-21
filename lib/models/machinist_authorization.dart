/// Rodzaje autoryzacji maszynisty: linia/stacja albo seria (model) taboru —
/// każdy typ pociągu osobno, bo to osobne uprawnienia.
enum AuthorizationType {
  m1('M1', 'Linia M1'),
  m2('M2', 'Linia M2'),
  stp('STP', 'Stacja techniczno-postojowa'),
  seria81('SERIA_81', 'Seria 81'),
  metropolis('METROPOLIS', 'Metropolis'),
  inspiro('INSPIRO', 'Inspiro'),
  skoda('SKODA', 'Skoda');

  final String code;
  final String label;

  const AuthorizationType(this.code, this.label);

  static AuthorizationType? fromCode(String? code) {
    for (final type in values) {
      if (type.code == code) return type;
    }
    return null;
  }
}

/// Liczba miesięcy bez jazdy danym typem/linią, po której autoryzacja jest
/// tracona — zgodnie z zasadą operatora.
const authorizationValidityMonths = 6;

DateTime addMonths(DateTime date, int months) {
  final totalMonths = date.month - 1 + months;
  final year = date.year + totalMonths ~/ 12;
  final month = totalMonths % 12 + 1;
  final daysInTargetMonth = DateTime(year, month + 1, 0).day;
  final day = date.day > daysInTargetMonth ? daysInTargetMonth : date.day;
  return DateTime(year, month, day, date.hour, date.minute, date.second);
}

/// Pojedyncza autoryzacja maszynisty. [lastRideAt] to data ostatniej jazdy
/// danym typem/linią — autoryzacja wygasa sama, jeśli minie od niej
/// [authorizationValidityMonths] miesięcy bez kolejnej jazdy (zasada
/// operatora), więc nie ma tu ręcznie wpisywanej daty ważności, tylko punkt
/// odniesienia. [updatedBy] to uid administratora/instruktora, który ją
/// ostatnio zaktualizował; w przyszłości może też przyjąć wartość "system",
/// gdy autoryzacje zacznie odświeżać automatyczny proces zamiast człowieka
/// z panelu (np. na podstawie służb — patrz AuthorizationsEditor).
class MachinistAuthorization {
  final AuthorizationType type;
  final DateTime lastRideAt;
  final String updatedBy;

  MachinistAuthorization({
    required this.type,
    required this.lastRideAt,
    required this.updatedBy,
  });

  DateTime get expiresAt => addMonths(lastRideAt, authorizationValidityMonths);

  bool get isExpired => expiresAt.isBefore(DateTime.now());

  Map<String, dynamic> toMap() => {
        'type': type.code,
        'lastRideAt': lastRideAt.toIso8601String(),
        'updatedBy': updatedBy,
      };

  static MachinistAuthorization? fromMap(Map<String, dynamic> map) {
    final type = AuthorizationType.fromCode(map['type'] as String?);
    if (type == null) return null;
    final lastRideRaw = map['lastRideAt'] as String?;
    final lastRideAt = lastRideRaw != null ? DateTime.tryParse(lastRideRaw) : null;
    if (lastRideAt == null) return null;
    return MachinistAuthorization(
      type: type,
      lastRideAt: lastRideAt,
      updatedBy: map['updatedBy'] as String? ?? '',
    );
  }

  /// Parsuje wartość pola `authorizations` z dokumentu Firestore (lista map),
  /// pomijając wpisy, których nie da się rozpoznać.
  static List<MachinistAuthorization> listFromDynamic(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((m) => fromMap(Map<String, dynamic>.from(m)))
        .whereType<MachinistAuthorization>()
        .toList();
  }
}
