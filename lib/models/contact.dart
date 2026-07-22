class Contact {
  final String lastName;
  final String firstName;
  final String evidenceNumber; // Nr ew. (4 cyfry) — numer służbowy
  final String? driverNumber; // Nr M-sty (3 cyfry) — numer prawa kierowania
  final String? driverStatus; // np. "kursant od 11.05.2026", gdy brak numeru
  final String mobile; // 9 cyfr
  final String? secondaryPhone; // dodatkowy numer (stacjonarny/służbowy) z pliku

  Contact({
    required this.lastName,
    required this.firstName,
    required this.evidenceNumber,
    this.driverNumber,
    this.driverStatus,
    required this.mobile,
    this.secondaryPhone,
  });

  String get fullName => '$firstName $lastName';

  /// Klucz do dopasowania po imieniu i nazwisku (bez uwzględniania wielkości liter i spacji).
  String get nameKey => '${firstName.trim().toLowerCase()}|${lastName.trim().toLowerCase()}';

  /// "000" w numerze maszynisty oznacza kursanta bez jeszcze nadanego numeru
  /// — używane m.in. do kolorowania płachty (patrz DutyRosterScreen).
  bool get isTrainee => driverNumber == '000';

  Map<String, dynamic> toMap() => {
        'lastName': lastName,
        'firstName': firstName,
        'evidenceNumber': evidenceNumber,
        'driverNumber': driverNumber,
        'driverStatus': driverStatus,
        'mobile': mobile,
        'secondaryPhone': secondaryPhone,
      };

  factory Contact.fromMap(Map<String, dynamic> map) => Contact(
        lastName: map['lastName'] as String? ?? '',
        firstName: map['firstName'] as String? ?? '',
        evidenceNumber: map['evidenceNumber'] as String? ?? '',
        driverNumber: map['driverNumber'] as String?,
        driverStatus: map['driverStatus'] as String?,
        mobile: map['mobile'] as String? ?? '',
        secondaryPhone: map['secondaryPhone'] as String?,
      );
}
