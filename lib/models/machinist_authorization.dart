/// Rodzaje autoryzacji maszynisty: stacja albo konkretny typ taboru — każdy
/// osobno, bo to osobne uprawnienia. Seria81/Alstom/Tojka nie są dzielone na
/// linie (te tabory jeżdżą wyłącznie po M1), ale Siemens i Skoda są — oba
/// jeżdżą i po M1, i po M2, więc autoryzacja musi to rozróżniać.
enum AuthorizationType {
  stp('STP', 'Stacja techniczno-postojowa'),
  seria81('SERIA_81', 'Seria81'),
  alstom('ALSTOM', 'Alstom'),
  tojka('TOJKA', 'Tojka'),
  siemensM1('SIEMENS_M1', 'Siemens M1'),
  siemensM2('SIEMENS_M2', 'Siemens M2'),
  skodaM1('SKODA_M1', 'Skoda M1'),
  skodaM2('SKODA_M2', 'Skoda M2');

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
/// odniesienia. [updatedBy] to zwykle uid administratora/instruktora, który
/// ją ostatnio zaktualizował — może też przyjąć wartość "system", gdy
/// autoryzację przedłużył automatyczny proces przy rozpoczęciu służby danym
/// taborem, nie człowiek z panelu (patrz Cloud Function
/// extendAuthorizationOnShiftStart).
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
    final lastRideAt = lastRideRaw != null
        ? DateTime.tryParse(lastRideRaw)
        : null;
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
