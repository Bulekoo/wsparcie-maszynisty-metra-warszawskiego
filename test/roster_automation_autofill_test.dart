import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/roster_automation_settings.dart';

void main() {
  // Poniedziałek — grupa Pon-czw, reguły M1: 4→10, 5→13, 6→7, 7→3, 8→8, 9→9.
  final monday = DateTime(2026, 7, 6);
  const wakacje = RosterAutomationSettings(wakacyjny: true, swapRules: RosterAutomationSettings.defaultSwapRules);

  String? fill(String teamId, Map<String, int>? prev, {RosterAutomationSettings settings = wakacje}) =>
      autoFillObiegForTeam(settings: settings, line: 'M1', teamId: teamId, date: monday, previousObiegByTeam: prev);

  group('F059 — autouzupełnianie w okresie wakacyjnym bez wczorajszej płachty', () {
    test('drużyna 1–13 zostaje PUSTA, gdy wczorajszej płachty nie udało się pobrać (null)', () {
      // Drużyna III wczoraj jechała obieg 07 (→ dziś 03), ale tego nie wiemy;
      // liczenie od numeru drużyny (3 → brak reguły → "XX" albo inny obieg)
      // wyglądałoby jak wynik, a byłoby zgadywaniem.
      expect(fill('III', null), isNull);
      expect(fill('VII', null), isNull);
    });

    test('z wczorajszą płachtą łańcuch liczy się od wczorajszego obiegu', () {
      expect(fill('III', {'III': 7}), '03');
    });

    test('płachta jest, ale drużyny w niej nie było — udokumentowany fallback do numeru drużyny', () {
      expect(fill('VII', {}), '03');
    });

    test('drużyny spoza 1–13 i okres niewakacyjny nie zależą od wczorajszej płachty', () {
      expect(fill('XIV', null), '14');
      expect(fill('III', null, settings: RosterAutomationSettings.defaults), '03');
    });
  });
}
