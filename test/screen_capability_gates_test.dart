import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/capability.dart';
import 'package:maszynista_metra/models/line_speed_restriction.dart';
import 'package:maszynista_metra/models/staff_position.dart';

/// Ekrany pytają o uprawnienie (`appUser.can(...)`) albo o `isAdmin`, nigdy
/// o stanowisko. Te testy pilnują dwóch rzeczy naraz:
///  1. status nowego ograniczenia prędkości zgadza się z tym, co wymuszają
///     firestore.rules (`confirmed` wyłącznie z `manage_traffic`),
///  2. konta sprzed stanowisk (dawne `role`) widzą na przepiętych ekranach
///     dokładnie to, co dawał im warunek "instruktor lub administrator" /
///     "administrator" — nikt nie traci dostępu po aktualizacji.
void main() {
  // Cztery dawne role jako kody z Firestore — celowo bez enuma UserRole,
  // żeby test przeżył jego usunięcie po przepięciu całej aplikacji.
  const legacyRoles = ['maszynista', 'starszy_maszynista', 'instruktor', 'administrator'];

  // Tak wygląda dostęp konta wczytanego ze starego dokumentu, zanim
  // administrator nada stanowisko (to samo wylicza AppUser bez jawnego access).
  UserAccess legacyUser(String role, {bool isBetaTester = false}) =>
      UserAccess.fromUserData({'role': role, 'isBetaTester': isBetaTester});

  group('status nowego ograniczenia prędkości (initialRestrictionStatusFor)', () {
    test('każde stanowisko: confirmed dokładnie wtedy, gdy tabela daje manageTraffic', () {
      for (final p in StaffPosition.values) {
        final expected = kPositionCapabilities[p]!.contains(Capability.manageTraffic)
            ? RestrictionStatus.confirmed
            : RestrictionStatus.pending;
        expect(initialRestrictionStatusFor(UserAccess(position: p)), expected, reason: p.code);
      }
    });

    test('kto zarządza ruchem, a kto tylko zgłasza — jawnie, żeby zmiana tabeli była świadoma', () {
      RestrictionStatus of(StaffPosition p) => initialRestrictionStatusFor(UserAccess(position: p));
      for (final p in [
        StaffPosition.kierownik,
        StaffPosition.zastepcaKierownika,
        StaffPosition.inspektor,
        StaffPosition.instruktor,
        StaffPosition.dyspozytorMetra,
      ]) {
        expect(of(p), RestrictionStatus.confirmed, reason: p.code);
      }
      for (final p in [
        StaffPosition.mistrzPlacht,
        StaffPosition.mistrzGrafikow,
        StaffPosition.starszyMaszynista,
        StaffPosition.maszynista,
        StaffPosition.dyspozytorElektrowozowni,
        StaffPosition.mistrzWarsztatu,
        StaffPosition.warsztatowiec,
      ]) {
        expect(of(p), RestrictionStatus.pending, reason: p.code);
      }
    });

    test('administrator aplikacji i indywidualnie nadane uprawnienie też potwierdzają od razu', () {
      expect(
        initialRestrictionStatusFor(const UserAccess(position: StaffPosition.warsztatowiec, isAdmin: true)),
        RestrictionStatus.confirmed,
      );
      expect(
        initialRestrictionStatusFor(
          const UserAccess(position: StaffPosition.maszynista, extra: {Capability.manageTraffic}),
        ),
        RestrictionStatus.confirmed,
      );
      // Inne nadane uprawnienie nie robi z nikogo zarządzającego ruchem.
      expect(
        initialRestrictionStatusFor(
          const UserAccess(position: StaffPosition.maszynista, extra: {Capability.editDutyRoster}),
        ),
        RestrictionStatus.pending,
      );
    });

    test('brak zalogowanego użytkownika → pending (najmniej uprawnień)', () {
      expect(initialRestrictionStatusFor(null), RestrictionStatus.pending);
    });

    test('status zgadza się z regułą create: confirmed <=> can(manage_traffic), inaczej pending', () {
      // firestore.rules odrzuca zarówno 'confirmed' bez uprawnienia, jak i
      // 'pending' z uprawnieniem — klient musi trafić w obie strony.
      for (final p in StaffPosition.values) {
        for (final admin in [false, true]) {
          final access = UserAccess(position: p, isAdmin: admin);
          final status = initialRestrictionStatusFor(access);
          expect(
            status == RestrictionStatus.confirmed,
            access.can(Capability.manageTraffic),
            reason: '${p.code} admin=$admin',
          );
          expect(status, anyOf(RestrictionStatus.confirmed, RestrictionStatus.pending));
        }
      }
    });

    test('konta sprzed stanowisk: instruktor i administrator od razu aktywne, pozostali czekają', () {
      expect(initialRestrictionStatusFor(legacyUser('instruktor')), RestrictionStatus.confirmed);
      expect(initialRestrictionStatusFor(legacyUser('administrator')), RestrictionStatus.confirmed);
      expect(initialRestrictionStatusFor(legacyUser('starszy_maszynista')), RestrictionStatus.pending);
      expect(initialRestrictionStatusFor(legacyUser('maszynista')), RestrictionStatus.pending);
    });
  });

  group('konta sprzed stanowisk na przepiętych ekranach', () {
    // Uprawnienia, którymi ekrany zastąpiły warunek "instruktor lub
    // administrator": zamknięcia / ograniczenia / zamiana kolejności,
    // płachta (+ tabela, import), grafik (+ import), książki pokładowe
    // wszystkich składów, cudze zgłoszenia.
    const formerInstructorOrAdminGates = [
      Capability.manageTraffic,
      Capability.editDutyRoster,
      Capability.editMonthlySchedule,
      Capability.manageRollingStock,
      Capability.reviewReports,
    ];

    test('dawny warunek "instruktor lub administrator" == dzisiejsze can(...) dla każdej dawnej roli', () {
      for (final role in legacyRoles) {
        final user = legacyUser(role);
        final wasAllowed = role == 'instruktor' || role == 'administrator';
        for (final c in formerInstructorOrAdminGates) {
          expect(user.can(c), wasAllowed, reason: '$role / ${c.code}');
        }
      }
    });

    test('dawny warunek "administrator" == dzisiejsze isAdmin (pliki grafików, spis, narzędzia testowe, reset)', () {
      for (final role in legacyRoles) {
        expect(legacyUser(role).isAdmin, role == 'administrator', reason: role);
      }
    });

    test('auto-wykrywanie odjazdu: dawne "administrator lub beta" == can(experimental)', () {
      for (final role in legacyRoles) {
        for (final beta in [false, true]) {
          final user = legacyUser(role, isBetaTester: beta);
          expect(
            user.can(Capability.experimental),
            role == 'administrator' || beta,
            reason: '$role beta=$beta',
          );
        }
      }
    });
  });

  group('nowe stanowiska dostają dostęp przez tabelę, nie przez wyjątki w ekranach', () {
    UserAccess at(StaffPosition p) => UserAccess(position: p);

    test('Mistrz Płacht edytuje płachtę, ale nie grafik; Mistrz Grafików odwrotnie', () {
      expect(at(StaffPosition.mistrzPlacht).can(Capability.editDutyRoster), isTrue);
      expect(at(StaffPosition.mistrzPlacht).can(Capability.editMonthlySchedule), isFalse);
      expect(at(StaffPosition.mistrzGrafikow).can(Capability.editMonthlySchedule), isTrue);
      expect(at(StaffPosition.mistrzGrafikow).can(Capability.editDutyRoster), isFalse);
    });

    test('warsztat i dyspozytor elektrowozowni widzą książki wszystkich składów, maszynista tylko własnego', () {
      for (final p in [
        StaffPosition.mistrzWarsztatu,
        StaffPosition.warsztatowiec,
        StaffPosition.dyspozytorElektrowozowni,
      ]) {
        expect(at(p).can(Capability.manageRollingStock), isTrue, reason: p.code);
      }
      expect(at(StaffPosition.maszynista).can(Capability.manageRollingStock), isFalse);
      expect(at(StaffPosition.starszyMaszynista).can(Capability.manageRollingStock), isFalse);
    });

    test('żadne stanowisko samo z siebie nie daje narzędzi administratora ani funkcji eksperymentalnych', () {
      for (final p in StaffPosition.values) {
        expect(at(p).isAdmin, isFalse, reason: p.code);
        expect(at(p).can(Capability.experimental), isFalse, reason: p.code);
      }
    });
  });
}
