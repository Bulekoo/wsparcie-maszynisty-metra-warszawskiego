import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/capability.dart';
import 'package:maszynista_metra/models/staff_position.dart';

void main() {
  group('StaffPosition', () {
    test('kody są kontraktem z Firestore i regułami — żaden nie może się zmienić ani zdublować', () {
      expect(StaffPosition.values.map((p) => p.code).toList(), [
        'kierownik',
        'zastepca_kierownika',
        'mistrz_placht',
        'mistrz_grafikow',
        'inspektor',
        'instruktor',
        'starszy_maszynista',
        'maszynista',
        'dyspozytor_metra',
        'dyspozytor_elektrowozowni',
        'mistrz_warsztatu',
        'warsztatowiec',
      ]);
    });

    test('każde stanowisko ma etykietę, grupę i wiersz w tabeli uprawnień', () {
      for (final p in StaffPosition.values) {
        expect(p.label, isNotEmpty);
        expect(p.group.label, isNotEmpty);
        expect(kPositionCapabilities.containsKey(p), isTrue, reason: 'brak wiersza dla ${p.code}');
        expect(StaffPositionInfo.fromCode(p.code), p);
      }
    });

    test('nieznany lub pusty kod daje maszynistę — najmniej uprawnień', () {
      expect(StaffPositionInfo.fromCode(null), StaffPosition.maszynista);
      expect(StaffPositionInfo.fromCode('prezes'), StaffPosition.maszynista);
      expect(StaffPositionInfo.tryFromCode('prezes'), isNull);
    });

    test('tylko maszynista i starszy maszynista jeżdżą „z urzędu"', () {
      expect(StaffPosition.values.where((p) => p.isDriver), [
        StaffPosition.starszyMaszynista,
        StaffPosition.maszynista,
      ]);
    });
  });

  group('konta sprzed stanowisk (dawne pole role)', () {
    UserAccess legacy(String? role, [Map<String, dynamic> more = const {}]) =>
        UserAccess.fromUserData({'role': ?role, ...more});

    test('dawna rola przekłada się na stanowisko o tym samym kodzie', () {
      expect(legacy('maszynista').position, StaffPosition.maszynista);
      expect(legacy('starszy_maszynista').position, StaffPosition.starszyMaszynista);
      expect(legacy('instruktor').position, StaffPosition.instruktor);
      expect(legacy(null).position, StaffPosition.maszynista);
      for (final r in ['maszynista', 'starszy_maszynista', 'instruktor', null]) {
        expect(legacy(r).isAdmin, isFalse);
      }
    });

    test('dawny administrator zostaje administratorem aplikacji i może wszystko', () {
      final admin = legacy('administrator');
      expect(admin.isAdmin, isTrue);
      for (final c in Capability.values) {
        expect(admin.can(c), isTrue, reason: c.code);
      }
    });

    test('dawny instruktor nie traci NICZEGO, co dawało mu isInstruktorOrAdmin', () {
      // Lista = wszystko, co w regułach i ekranach przechodziło przez
      // "instruktor lub administrator" przed wprowadzeniem stanowisk.
      final instruktor = legacy('instruktor');
      for (final c in [
        Capability.drive,
        Capability.editDutyRoster,
        Capability.editMonthlySchedule,
        Capability.useBreakPlanner,
        Capability.manageTraffic,
        Capability.reviewReports,
        Capability.manageAuthorizations,
        Capability.manageRollingStock,
      ]) {
        expect(instruktor.can(c), isTrue, reason: c.code);
      }
      expect(instruktor.can(Capability.experimental), isFalse);
    });

    test('dawny maszynista i starszy maszynista mają tylko jazdę', () {
      for (final r in ['maszynista', 'starszy_maszynista']) {
        expect(legacy(r).effective, {Capability.drive}, reason: r);
      }
    });

    test('dawne indywidualne przełączniki stają się nadanymi uprawnieniami', () {
      final a = legacy('maszynista', {'canUseBreakPlanner': true, 'isBetaTester': true});
      expect(a.can(Capability.useBreakPlanner), isTrue);
      expect(a.can(Capability.experimental), isTrue);
      expect(a.can(Capability.editDutyRoster), isFalse);
    });
  });

  group('UserAccess', () {
    test('jawne stanowisko wygrywa z dawną rolą', () {
      final a = UserAccess.fromUserData({'role': 'instruktor', 'position': 'mistrz_grafikow'});
      expect(a.position, StaffPosition.mistrzGrafikow);
      expect(a.can(Capability.editMonthlySchedule), isTrue);
      expect(a.can(Capability.editDutyRoster), isFalse);
    });

    test('flaga isAdmin działa niezależnie od stanowiska i dawnej roli', () {
      final a = UserAccess.fromUserData({'role': 'maszynista', 'position': 'warsztatowiec', 'isAdmin': true});
      expect(a.position, StaffPosition.warsztatowiec);
      expect(a.isAdmin, isTrue);
      expect(a.can(Capability.editDutyRoster), isTrue);
    });

    test('nadane uprawnienia dokładają się do stanowiska; nieznane kody są ignorowane', () {
      final a = UserAccess.fromUserData({
        'position': 'maszynista',
        'extraCapabilities': ['use_break_planner', 'latanie', 42],
      });
      expect(a.extra, {Capability.useBreakPlanner});
      expect(a.effective, {Capability.drive, Capability.useBreakPlanner});
    });

    test('stanowiska spoza działu maszynistów nie prowadzą pociągów', () {
      for (final p in StaffPosition.values.where((p) => p.group != StaffGroup.maszynisci)) {
        expect(UserAccess(position: p).can(Capability.drive), isFalse, reason: p.code);
      }
      for (final p in StaffPosition.values.where((p) => p.group == StaffGroup.maszynisci)) {
        expect(UserAccess(position: p).can(Capability.drive), isTrue, reason: p.code);
      }
    });

    test('zapis i odczyt dokumentu użytkownika są odwracalne dla każdego stanowiska', () {
      for (final p in StaffPosition.values) {
        for (final admin in [false, true]) {
          final original = UserAccess(position: p, isAdmin: admin, extra: const {Capability.experimental});
          final restored = UserAccess.fromUserData(original.toUserData());
          expect(restored.position, p);
          expect(restored.isAdmin, admin);
          expect(restored.extra, {Capability.experimental});
        }
      }
    });

    test('dawne pole role zapisywane dla starszych wersji: administrator > poziom instruktora > reszta', () {
      String role(StaffPosition p, {bool admin = false}) =>
          UserAccess(position: p, isAdmin: admin).toUserData()['role'] as String;
      expect(role(StaffPosition.maszynista, admin: true), 'administrator');
      expect(role(StaffPosition.kierownik), 'instruktor');
      expect(role(StaffPosition.mistrzPlacht), 'instruktor');
      expect(role(StaffPosition.instruktor), 'instruktor');
      expect(role(StaffPosition.starszyMaszynista), 'starszy_maszynista');
      expect(role(StaffPosition.maszynista), 'maszynista');
      expect(role(StaffPosition.dyspozytorMetra), 'maszynista');
      expect(role(StaffPosition.warsztatowiec), 'maszynista');
    });

    test('kody uprawnień są kontraktem z regułami — żaden nie może się zmienić', () {
      expect(Capability.values.map((c) => c.code).toList(), [
        'drive',
        'edit_duty_roster',
        'edit_monthly_schedule',
        'use_break_planner',
        'manage_traffic',
        'review_reports',
        'manage_authorizations',
        'manage_rolling_stock',
        'issue_special_orders',
        'experimental',
      ]);
    });
  });
}
