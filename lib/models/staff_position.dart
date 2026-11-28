/// Stanowisko pracownika — to, KIM ktoś jest w zakładzie. Celowo oddzielone
/// od tego, CO wolno mu w aplikacji (patrz capability.dart): ekran i reguły
/// Firestore pytają o uprawnienie ("czy może edytować płachtę?"), a nie o
/// stanowisko, więc zmiana tego, kto co robi, to poprawka jednej tabeli
/// (kPositionCapabilities), a nie polowanie na `rola == instruktor` po
/// całym kodzie.
///
/// Kolejność wartości = kolejność na listach wyboru (hierarchia działu
/// maszynistów, potem stanowiska współpracujące).
enum StaffPosition {
  kierownik,
  zastepcaKierownika,
  mistrzPlacht,
  mistrzGrafikow,
  inspektor,
  instruktor,
  starszyMaszynista,
  maszynista,
  dyspozytorMetra,
  dyspozytorElektrowozowni,
  mistrzWarsztatu,
  warsztatowiec,
}

/// Do grupowania na listach (wybór stanowiska, filtr kont) — nie ma wpływu
/// na uprawnienia.
enum StaffGroup { maszynisci, dyspozytura, warsztat }

extension StaffGroupInfo on StaffGroup {
  String get label => switch (this) {
        StaffGroup.maszynisci => 'Dział maszynistów',
        StaffGroup.dyspozytura => 'Dyspozytura',
        StaffGroup.warsztat => 'Warsztat',
      };
}

extension StaffPositionInfo on StaffPosition {
  /// Kod zapisywany w Firestore (`users/{uid}.position`, `shifts.role`) i
  /// używany w firestore.rules — NIE zmieniać istniejących, bo to kontrakt
  /// z bazą i ze starszymi wersjami aplikacji. Kody `maszynista`,
  /// `starszy_maszynista` i `instruktor` są identyczne z dawnym polem
  /// `role`, żeby stare dokumenty czytały się bez migracji.
  String get code => switch (this) {
        StaffPosition.kierownik => 'kierownik',
        StaffPosition.zastepcaKierownika => 'zastepca_kierownika',
        StaffPosition.mistrzPlacht => 'mistrz_placht',
        StaffPosition.mistrzGrafikow => 'mistrz_grafikow',
        StaffPosition.inspektor => 'inspektor',
        StaffPosition.instruktor => 'instruktor',
        StaffPosition.starszyMaszynista => 'starszy_maszynista',
        StaffPosition.maszynista => 'maszynista',
        StaffPosition.dyspozytorMetra => 'dyspozytor_metra',
        StaffPosition.dyspozytorElektrowozowni => 'dyspozytor_elektrowozowni',
        StaffPosition.mistrzWarsztatu => 'mistrz_warsztatu',
        StaffPosition.warsztatowiec => 'warsztatowiec',
      };

  String get label => switch (this) {
        StaffPosition.kierownik => 'Kierownik Maszynistów',
        StaffPosition.zastepcaKierownika => 'Z-ca Kierownika Maszynistów',
        StaffPosition.mistrzPlacht => 'Mistrz Płacht',
        StaffPosition.mistrzGrafikow => 'Mistrz Grafików',
        StaffPosition.inspektor => 'Inspektor',
        StaffPosition.instruktor => 'Instruktor',
        StaffPosition.starszyMaszynista => 'Starszy Maszynista',
        StaffPosition.maszynista => 'Maszynista',
        StaffPosition.dyspozytorMetra => 'Dyspozytor Metra',
        StaffPosition.dyspozytorElektrowozowni => 'Dyspozytor Elektrowozowni',
        StaffPosition.mistrzWarsztatu => 'Mistrz Warsztatu',
        StaffPosition.warsztatowiec => 'Warsztatowiec',
      };

  StaffGroup get group => switch (this) {
        StaffPosition.kierownik ||
        StaffPosition.zastepcaKierownika ||
        StaffPosition.mistrzPlacht ||
        StaffPosition.mistrzGrafikow ||
        StaffPosition.inspektor ||
        StaffPosition.instruktor ||
        StaffPosition.starszyMaszynista ||
        StaffPosition.maszynista =>
          StaffGroup.maszynisci,
        StaffPosition.dyspozytorMetra || StaffPosition.dyspozytorElektrowozowni => StaffGroup.dyspozytura,
        StaffPosition.mistrzWarsztatu || StaffPosition.warsztatowiec => StaffGroup.warsztat,
      };

  /// Stanowisko, na którym jazda pociągiem jest codzienną pracą — służba
  /// rozpoczęta "jako" takie stanowisko to jazda (liczy się do ważności
  /// autoryzacji, wymaga checklisty, obiegu i pociągu). Pozostałe stanowiska
  /// z uprawnieniem do jazdy wybierają przy starcie służby, czy danego dnia
  /// jadą jako maszynista, czy pełnią swoją funkcję (patrz StartShiftScreen).
  bool get isDriver => this == StaffPosition.maszynista || this == StaffPosition.starszyMaszynista;

  /// Nieznany/pusty kod → [StaffPosition.maszynista] — to samo bezpieczne
  /// założenie co dawne UserRole.fromCode: najmniej uprawnień.
  static StaffPosition fromCode(String? code) =>
      tryFromCode(code) ?? StaffPosition.maszynista;

  static StaffPosition? tryFromCode(String? code) {
    if (code == null) return null;
    for (final p in StaffPosition.values) {
      if (p.code == code) return p;
    }
    return null;
  }
}

/// Dawne pole `users/{uid}.role` (maszynista / starszy_maszynista /
/// instruktor / administrator). "Administrator" nie jest stanowiskiem w
/// zakładzie, tylko technicznym uprawnieniem do zarządzania aplikacją —
/// w nowym modelu to osobna flaga `isAdmin`, niezależna od stanowiska.
const String kLegacyAdminRole = 'administrator';

/// Stanowisko z dokumentu użytkownika: nowe pole `position`, a dla kont
/// sprzed jego wprowadzenia — odpowiednik dawnej roli. Konto z dawną rolą
/// `administrator` nie niosło informacji o stanowisku, więc dostaje
/// [StaffPosition.maszynista] do czasu, aż administrator ustawi właściwe
/// (uprawnień to nie zmienia — administrator i tak może wszystko).
StaffPosition positionFromUserData(Map<String, dynamic> data) {
  final explicit = StaffPositionInfo.tryFromCode(data['position'] as String?);
  if (explicit != null) return explicit;
  return StaffPositionInfo.fromCode(data['role'] as String?);
}

bool isAdminFromUserData(Map<String, dynamic> data) =>
    data['isAdmin'] == true || data['role'] == kLegacyAdminRole;

/// Wartość dawnego pola `role`, którą NADAL zapisujemy obok `position` i
/// `isAdmin` — wyłącznie dla zgodności: starsze wersje aplikacji na
/// telefonach, storage.rules i Cloud Functions sprzed tej zmiany rozumieją
/// tylko cztery dawne role. To zgrubny odpowiednik ("poziom"), nie źródło
/// prawdy; nowy kod nigdy nie podejmuje na jego podstawie decyzji.
String legacyRoleCodeFor({required StaffPosition position, required bool isAdmin}) {
  if (isAdmin) return kLegacyAdminRole;
  return switch (position) {
    StaffPosition.kierownik ||
    StaffPosition.zastepcaKierownika ||
    StaffPosition.mistrzPlacht ||
    StaffPosition.mistrzGrafikow ||
    StaffPosition.inspektor ||
    StaffPosition.instruktor =>
      'instruktor',
    StaffPosition.starszyMaszynista => 'starszy_maszynista',
    StaffPosition.maszynista ||
    StaffPosition.dyspozytorMetra ||
    StaffPosition.dyspozytorElektrowozowni ||
    StaffPosition.mistrzWarsztatu ||
    StaffPosition.warsztatowiec =>
      'maszynista',
  };
}
