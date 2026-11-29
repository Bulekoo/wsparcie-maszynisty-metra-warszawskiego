import 'staff_position.dart';

/// Uprawnienie — CO wolno w aplikacji. Ekrany i reguły Firestore pytają
/// wyłącznie o uprawnienia (`appUser.can(Capability.x)` / `can('x')` w
/// firestore.rules), nigdy o stanowisko. Skąd ktoś ma uprawnienie:
///  1. ze stanowiska — tabela [kPositionCapabilities],
///  2. z indywidualnego nadania przez administratora
///     (`users/{uid}.extraCapabilities`),
///  3. administrator aplikacji (`isAdmin`) ma wszystkie.
enum Capability {
  drive,
  editDutyRoster,
  editMonthlySchedule,
  useBreakPlanner,
  manageTraffic,
  reviewReports,
  manageAuthorizations,
  manageRollingStock,
  issueSpecialOrders,
  experimental,
}

extension CapabilityInfo on Capability {
  /// Kod w Firestore (`extraCapabilities`) i w firestore.rules — kontrakt,
  /// nie zmieniać istniejących.
  String get code => switch (this) {
        Capability.drive => 'drive',
        Capability.editDutyRoster => 'edit_duty_roster',
        Capability.editMonthlySchedule => 'edit_monthly_schedule',
        Capability.useBreakPlanner => 'use_break_planner',
        Capability.manageTraffic => 'manage_traffic',
        Capability.reviewReports => 'review_reports',
        Capability.manageAuthorizations => 'manage_authorizations',
        Capability.manageRollingStock => 'manage_rolling_stock',
        Capability.issueSpecialOrders => 'issue_special_orders',
        Capability.experimental => 'experimental',
      };

  String get label => switch (this) {
        Capability.drive => 'Prowadzenie pociągu',
        Capability.editDutyRoster => 'Edycja płacht',
        Capability.editMonthlySchedule => 'Edycja grafików',
        Capability.useBreakPlanner => 'Generator przerw',
        Capability.manageTraffic => 'Zarządzanie ruchem',
        Capability.reviewReports => 'Zgłoszenia i raporty wszystkich',
        Capability.manageAuthorizations => 'Autoryzacje maszynistów',
        Capability.manageRollingStock => 'Książki pokładowe taboru',
        Capability.issueSpecialOrders => 'Wydawanie rozkazów szczególnych',
        Capability.experimental => 'Funkcje eksperymentalne',
      };

  String get description => switch (this) {
        Capability.drive =>
          'Rozpoczynanie służby jako maszynista, zegar punktualności, checklisty przed i po jeździe.',
        Capability.editDutyRoster =>
          'Płachta dnia: obsada drużyn i rezerw, obiegi i pociągi, skreślenia, zatwierdzanie, import ze zdjęcia.',
        Capability.editMonthlySchedule => 'Grafik miesięczny: osoby, zmiany, legenda godzin, import.',
        Capability.useBreakPlanner => 'Planowanie przerw i podmian; wgląd w aktywne służby na linii.',
        Capability.manageTraffic =>
          'Zamknięcia odcinków, potwierdzanie i odwoływanie ograniczeń prędkości, zamiana kolejności pociągów.',
        Capability.reviewReports =>
          'Edycja i usuwanie cudzych zgłoszeń, raporty i płynność jazdy cudzych służb.',
        Capability.manageAuthorizations => 'Nadawanie i zmiana autoryzacji (linie, stacje, serie taboru).',
        Capability.manageRollingStock => 'Książki pokładowe wszystkich składów, nie tylko własnego.',
        Capability.issueSpecialOrders =>
          'Wydawanie i odwoływanie rozkazów szczególnych „S" i „O"; wgląd w aktywne służby, żeby wskazać pociąg.',
        Capability.experimental => 'Funkcje w fazie testów, np. automatyczne wykrywanie odjazdu.',
      };

  static Capability? tryFromCode(String? code) {
    if (code == null) return null;
    for (final c in Capability.values) {
      if (c.code == code) return c;
    }
    return null;
  }
}

const Set<Capability> _management = {
  Capability.drive,
  Capability.editDutyRoster,
  Capability.editMonthlySchedule,
  Capability.useBreakPlanner,
  Capability.manageTraffic,
  Capability.reviewReports,
  Capability.manageAuthorizations,
  Capability.manageRollingStock,
};

/// JEDYNE miejsce, w którym zapisane jest, co wolno któremu stanowisku.
/// firestore.rules ma kopię tej tabeli (blok między znacznikami
/// "position-capabilities") — test `position_capabilities_rules_test.dart`
/// pada, gdy się rozjadą, więc po każdej zmianie tutaj trzeba przegenerować
/// blok w regułach (test wypisuje gotowy tekst) i wdrożyć reguły.
///
/// [StaffPosition.instruktor] ma dokładnie to, co dawna rola "instruktor"
/// (wszystko, co w regułach przechodziło przez isInstruktorOrAdmin), żeby
/// po wdrożeniu nikt z dotychczasowych użytkowników nie stracił dostępu.
/// Zawężenie instruktora do spraw szkoleniowych — gdy właściwe osoby
/// dostaną już stanowiska Mistrza Płacht / Grafików — to zmiana tej linii.
const Map<StaffPosition, Set<Capability>> kPositionCapabilities = {
  StaffPosition.kierownik: _management,
  StaffPosition.zastepcaKierownika: _management,
  StaffPosition.mistrzPlacht: {Capability.drive, Capability.editDutyRoster, Capability.useBreakPlanner},
  StaffPosition.mistrzGrafikow: {Capability.drive, Capability.editMonthlySchedule},
  StaffPosition.inspektor: {Capability.drive, Capability.manageTraffic, Capability.reviewReports},
  StaffPosition.instruktor: _management,
  StaffPosition.starszyMaszynista: {Capability.drive},
  StaffPosition.maszynista: {Capability.drive},
  StaffPosition.dyspozytorMetra: {Capability.manageTraffic, Capability.issueSpecialOrders},
  StaffPosition.dyspozytorElektrowozowni: {Capability.manageRollingStock, Capability.issueSpecialOrders},
  StaffPosition.mistrzWarsztatu: {Capability.manageRollingStock},
  StaffPosition.warsztatowiec: {Capability.manageRollingStock},
};

/// Kto to jest i co mu wolno — wyliczone raz z dokumentu użytkownika.
class UserAccess {
  final StaffPosition position;

  /// Administrator aplikacji: konta, stanowiska, spis telefonów, beacony,
  /// ustawienia. Techniczne uprawnienie niezależne od stanowiska — ma też
  /// wszystkie [Capability].
  final bool isAdmin;

  /// Uprawnienia nadane tej osobie indywidualnie, ponad to, co daje
  /// stanowisko.
  final Set<Capability> extra;

  const UserAccess({
    this.position = StaffPosition.maszynista,
    this.isAdmin = false,
    this.extra = const {},
  });

  /// Dokument `users/{uid}`. Rozumie też dawne pola sprzed stanowisk:
  /// `role`, `canUseBreakPlanner`, `isBetaTester`.
  factory UserAccess.fromUserData(Map<String, dynamic> data) {
    final extra = <Capability>{};
    final raw = data['extraCapabilities'];
    if (raw is List) {
      for (final code in raw) {
        final c = CapabilityInfo.tryFromCode(code is String ? code : null);
        if (c != null) extra.add(c);
      }
    }
    if (data['canUseBreakPlanner'] == true) extra.add(Capability.useBreakPlanner);
    if (data['isBetaTester'] == true) extra.add(Capability.experimental);
    return UserAccess(
      position: positionFromUserData(data),
      isAdmin: isAdminFromUserData(data),
      extra: extra,
    );
  }

  Set<Capability> get fromPosition => kPositionCapabilities[position] ?? const {};

  bool can(Capability capability) =>
      isAdmin || fromPosition.contains(capability) || extra.contains(capability);

  Set<Capability> get effective =>
      isAdmin ? Capability.values.toSet() : {...fromPosition, ...extra};

  /// Pola do zapisu w `users/{uid}` — nowe (`position`, `isAdmin`,
  /// `extraCapabilities`) plus dawne, utrzymywane dla starszych wersji
  /// aplikacji i funkcji chmurowych (patrz [legacyRoleCodeFor]).
  Map<String, dynamic> toUserData() => {
        'position': position.code,
        'isAdmin': isAdmin,
        'extraCapabilities': (extra.map((c) => c.code).toList()..sort()),
        'role': legacyRoleCodeFor(position: position, isAdmin: isAdmin),
        'canUseBreakPlanner': extra.contains(Capability.useBreakPlanner),
        'isBetaTester': extra.contains(Capability.experimental),
      };
}
