import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/data/repositories/departure_confirmation_repository.dart';

void main() {
  group('DepartureConfirmationRepository.dateKeyFor', () {
    test('w ciągu dnia klucz to zwykła data kalendarzowa', () {
      expect(
        DepartureConfirmationRepository.dateKeyFor(DateTime(2026, 9, 29, 23, 23)),
        '2026-09-29',
      );
      expect(
        DepartureConfirmationRepository.dateKeyFor(DateTime(2026, 9, 29, 4, 5)),
        '2026-09-29',
      );
    });

    test('po północy, przed 3:00, klucz to wciąż WCZORAJSZA doba rozkładowa', () {
      // Kurs 23:23 A1 → 00:00 A23: odjazd z A1 potwierdzony przed północą i
      // odjazd z A20 potwierdzony o 00:01 muszą leżeć pod tym samym kluczem —
      // inaczej zegar po powrocie z usterki nie widzi wcześniejszych ✓, a
      // Sytuacja ruchowa otwarta przed północą nasłuchuje złej daty.
      final beforeMidnight = DepartureConfirmationRepository.dateKeyFor(DateTime(2026, 9, 29, 23, 59));
      final afterMidnight = DepartureConfirmationRepository.dateKeyFor(DateTime(2026, 9, 30, 0, 1));
      final lateNight = DepartureConfirmationRepository.dateKeyFor(DateTime(2026, 9, 30, 2, 59));
      expect(afterMidnight, beforeMidnight);
      expect(lateNight, beforeMidnight);
      expect(afterMidnight, '2026-09-29');
    });

    test('od 3:00 zaczyna się nowa doba rozkładowa — ten sam próg co DayTypeCode.fromServiceDay', () {
      expect(
        DepartureConfirmationRepository.dateKeyFor(DateTime(2026, 9, 30, 3, 0)),
        '2026-09-30',
      );
    });
  });
}
