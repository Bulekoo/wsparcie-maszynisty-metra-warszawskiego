import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/utils/checklist_cycle.dart';

void main() {
  final boundary = DateTime(2026, 10, 6, 14, 0); // ostatnie zakończenie służby na TYM urządzeniu

  group('F044/F084: zerowanie checklisty przed startem nowej służby', () {
    test('służba zaczęta po granicy i już nieaktywna → wczorajsze zaznaczenia są nieaktualne', () {
      // Wczoraj: odhaczył, zaczął służbę, zakończył ją na webie (granica tu
      // nie ruszyła). Dziś startuje znowu na telefonie.
      expect(
        shouldResetChecklistCycleBeforeShiftStart(
          cycleBoundary: boundary,
          lastShiftStartedAt: DateTime(2026, 10, 6, 15, 0),
          hasActiveShift: false,
        ),
        isTrue,
      );
    });

    test('nieudane endShift (offline) → przy następnym starcie też zerujemy', () {
      expect(
        shouldResetChecklistCycleBeforeShiftStart(
          cycleBoundary: boundary,
          lastShiftStartedAt: DateTime(2026, 10, 7, 4, 30),
          hasActiveShift: false,
        ),
        isTrue,
      );
    });

    test('służba zakończona normalnie (granica po starcie) → zaznaczenia już czyste, nic nie robimy', () {
      expect(
        shouldResetChecklistCycleBeforeShiftStart(
          cycleBoundary: boundary,
          lastShiftStartedAt: DateTime(2026, 10, 6, 5, 0),
          hasActiveShift: false,
        ),
        isFalse,
      );
    });

    test('odhaczył parę pozycji, wycofał się z bramki i wraca — od granicy nikt nie zaczął służby', () {
      expect(
        shouldResetChecklistCycleBeforeShiftStart(
          cycleBoundary: boundary,
          lastShiftStartedAt: null,
          hasActiveShift: false,
        ),
        isFalse,
      );
    });

    test('aktywna służba nigdy nie traci zaznaczeń', () {
      expect(
        shouldResetChecklistCycleBeforeShiftStart(
          cycleBoundary: boundary,
          lastShiftStartedAt: DateTime(2026, 10, 7, 4, 30),
          hasActiveShift: true,
        ),
        isFalse,
      );
    });
  });
}
