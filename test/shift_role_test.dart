import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/capability.dart';
import 'package:maszynista_metra/models/shift.dart';
import 'package:maszynista_metra/models/staff_position.dart';

Shift _shiftWithRoleCode(String? code) => Shift.fromMap('s1', {'uid': 'u1', 'role': ?code});

void main() {
  group('Shift.role — jako kto pełniona była służba', () {
    test('kod stanowiska z Firestore czyta się jako to samo stanowisko', () {
      for (final p in StaffPosition.values) {
        expect(_shiftWithRoleCode(p.code).role, p, reason: p.code);
      }
    });

    test('jazda to wyłącznie służba jako maszynista albo starszy maszynista', () {
      // Po tych dwóch kodach Cloud Function extendAuthorizationOnShiftStart
      // przedłuża autoryzacje — isDriverShift musi znaczyć dokładnie to samo.
      expect(
        StaffPosition.values.where((p) => _shiftWithRoleCode(p.code).isDriverShift).map((p) => p.code),
        unorderedEquals(['maszynista', 'starszy_maszynista']),
      );
    });

    test('dawna służba „jako administrator" czyta się jako instruktor — bez jazdy', () {
      final shift = _shiftWithRoleCode('administrator');
      expect(shift.role, StaffPosition.instruktor);
      expect(shift.isDriverShift, isFalse);
    });

    test('brak albo nieznany kod to maszynista — jak przed wprowadzeniem stanowisk', () {
      expect(_shiftWithRoleCode(null).role, StaffPosition.maszynista);
      expect(_shiftWithRoleCode('prezes').role, StaffPosition.maszynista);
      expect(_shiftWithRoleCode(null).isDriverShift, isTrue);
    });
  });

  group('shiftRoleChoices — „jako kto dziś" przy rozpoczynaniu służby', () {
    test('stanowisko jeżdżące z urzędu nie ma wyboru', () {
      expect(shiftRoleChoices(const UserAccess()), [StaffPosition.maszynista]);
      expect(
        shiftRoleChoices(const UserAccess(position: StaffPosition.starszyMaszynista)),
        [StaffPosition.starszyMaszynista],
      );
    });

    test('każde niejeżdżące stanowisko z uprawnieniem do jazdy wybiera: swoja funkcja albo maszynista', () {
      final withDrive = StaffPosition.values.where(
        (p) => !p.isDriver && UserAccess(position: p).can(Capability.drive),
      );
      // Zabezpieczenie przed pustą pętlą, gdyby tabela uprawnień się zmieniła.
      expect(withDrive, contains(StaffPosition.mistrzPlacht));
      for (final p in withDrive) {
        expect(shiftRoleChoices(UserAccess(position: p)), [p, StaffPosition.maszynista], reason: p.code);
      }
    });

    test('dawny instruktor: domyślnie instruktor (bez jazdy), do wyboru maszynista — jak dotąd', () {
      final choices = shiftRoleChoices(UserAccess.fromUserData({'role': 'instruktor'}));
      expect(choices, [StaffPosition.instruktor, StaffPosition.maszynista]);
      expect(choices.first.isDriver, isFalse);
    });

    test('dawny administrator nadal może przetestować obie ścieżki: jazdę i służbę bez jazdy', () {
      // Konto z dawną rolą „administrator" nie niosło stanowiska, więc ma
      // maszynistę — bez dodatkowej pozycji „instruktor" straciłby ścieżkę
      // bez jazdy, którą dawniej dawał mu wybór „administrator".
      final choices = shiftRoleChoices(UserAccess.fromUserData({'role': 'administrator'}));
      expect(choices, [StaffPosition.maszynista, StaffPosition.instruktor]);
    });

    test('administrator na niejeżdżącym stanowisku: swoja funkcja, maszynista i testowo instruktor', () {
      expect(
        shiftRoleChoices(const UserAccess(position: StaffPosition.mistrzGrafikow, isAdmin: true)),
        [StaffPosition.mistrzGrafikow, StaffPosition.maszynista, StaffPosition.instruktor],
      );
      // Bez dublowania, gdy administrator sam jest instruktorem.
      expect(
        shiftRoleChoices(const UserAccess(position: StaffPosition.instruktor, isAdmin: true)),
        [StaffPosition.instruktor, StaffPosition.maszynista],
      );
    });

    test('stanowisko bez uprawnienia do jazdy nie dostaje opcji „maszynista"', () {
      for (final p in [StaffPosition.dyspozytorMetra, StaffPosition.warsztatowiec]) {
        expect(shiftRoleChoices(UserAccess(position: p)), [p], reason: p.code);
      }
    });

    test('jazda nadana indywidualnie też daje wybór „maszynista"', () {
      expect(
        shiftRoleChoices(const UserAccess(position: StaffPosition.dyspozytorMetra, extra: {Capability.drive})),
        [StaffPosition.dyspozytorMetra, StaffPosition.maszynista],
      );
    });

    test('każda możliwa do wybrania jazda zapisuje kod, po którym liczone są autoryzacje', () {
      for (final p in StaffPosition.values) {
        for (final admin in [false, true]) {
          final choices = shiftRoleChoices(UserAccess(position: p, isAdmin: admin));
          expect(choices.toSet().length, choices.length, reason: 'duplikat na liście dla ${p.code}');
          for (final c in choices.where((c) => c.isDriver)) {
            expect(['maszynista', 'starszy_maszynista'], contains(c.code));
          }
        }
      }
    });
  });
}
