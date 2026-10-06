import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/team_shift_hours.dart';

void main() {
  group('TeamShiftHoursSettings (F007 — wyczyszczenie godzin drużyny ją wyłącza)', () {
    test('pusta mapa drużyny w dokumencie to jawne wyłączenie, nie powrót do domyślnych', () {
      // Tak wygląda dokument po zapisaniu z panelu drużyny 7 z pustymi polami.
      final settings = TeamShiftHoursSettings.fromMap({
        'byTeam': {'7': <String, dynamic>{}},
      });

      expect(settings.forTeamNumber(7), isNull);
      // Reszta nadal z domyślnych.
      expect(settings.forTeamNumber(8)?.forShift(1)?.startMinutes, 6 * 60);
    });

    test('zapis wyczyszczonej drużyny przechodzi przez toMap/fromMap jako wyłączona', () {
      final saved = TeamShiftHoursSettings(
        byTeam: {
          7: const TeamShiftHours(),
          8: const TeamShiftHours(
            shift1: ShiftWindow(startMinutes: 5 * 60, endMinutes: 13 * 60),
          ),
        },
      ).toMap();

      expect((saved['byTeam'] as Map)['7'], isEmpty);

      final reloaded = TeamShiftHoursSettings.fromMap(saved);
      expect(reloaded.forTeamNumber(7), isNull);
      expect(reloaded.forTeamNumber(8)?.forShift(1)?.startMinutes, 5 * 60);
      // Drużyna 8 ma tylko zmianę I — zapisane zmiany nadpisują domyślne w całości.
      expect(reloaded.forTeamNumber(8)?.forShift(2), isNull);
    });

    test('brak klucza (drużyna nigdy nie ruszana w panelu) nadal daje domyślne godziny', () {
      final settings = TeamShiftHoursSettings.fromMap({'byTeam': <String, dynamic>{}});
      expect(settings.forTeamNumber(7)?.forShift(1)?.startMinutes, 6 * 60);
      expect(TeamShiftHoursSettings.fromMap(null).forTeamNumber(25)?.forShift(3), isNull);
    });
  });
}
