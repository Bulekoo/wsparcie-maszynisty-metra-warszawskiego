import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/relief_break.dart';
import 'package:maszynista_metra/services/relief_shift_window.dart';

int hms(int h, int m) => h * 3600 + m * 60;

StationEvent _ev(int t) => StationEvent(t: t, station: BreakStation.a1, dir: ReliefDir.mlociny);

void main() {
  group('BreakShiftWindow.shift2 — tripwire regresji (bez zmian)', () {
    final w = BreakShiftWindow.shift2;
    test('godziny zgadzają się dokładnie z dotychczasowymi zaszytymi stałymi', () {
      expect(w.start, hms(14, 0));
      expect(w.end, hms(22, 0));
      expect(w.earliest, hms(14, 30));
      expect(w.latestFirst, hms(18, 20));
      expect(w.onlyPolLatest, hms(18, 15));
      expect(w.latestSecond, hms(20, 0));
      expect(w.reliefOnLine, hms(21, 0));
      expect(w.entryAnchor, hms(12, 0));
      expect(w.defaultEntry, hms(14, 0));
    });
  });

  group('BreakShiftWindow.shift1 — potwierdzone wprost przez maszynistę', () {
    final w = BreakShiftWindow.shift1;
    test('minimum 6:00, maksimum 13:00 (realne przejęcie 1→2 od 13:10, nie grafikowe 14:00)', () {
      expect(w.start, hms(6, 0));
      expect(w.earliest, hms(6, 0));
      expect(w.end, hms(13, 0));
    });
    test('jeden twardy sufit 13:00 dla wszystkich przerw (bez dwustopniowego podziału)', () {
      expect(w.latestFirst, hms(13, 0));
      expect(w.onlyPolLatest, hms(13, 0));
      expect(w.latestSecond, hms(13, 0));
    });
    test('reliefOnLine/entryAnchor — wyprowadzone przez analogię (do sanity-checku w boju)', () {
      expect(w.reliefOnLine, hms(12, 0));
      expect(w.entryAnchor, hms(4, 0));
      expect(w.defaultEntry, hms(6, 0));
    });
  });

  test('BreakShiftWindow.forShift wybiera właściwe okno', () {
    expect(BreakShiftWindow.forShift(1), same(BreakShiftWindow.shift1));
    expect(BreakShiftWindow.forShift(2), same(BreakShiftWindow.shift2));
  });

  group('firstEventAfterGap', () {
    test('znajduje pierwsze zdarzenie po luce >60 min, na progu lub później', () {
      final events = [_ev(0), _ev(hms(6, 0) + 3601)];
      expect(firstEventAfterGap(events, anchorT: hms(6, 0)), hms(6, 0) + 3601);
    });
    test('zwraca null, gdy nie ma luki >60 min', () {
      final events = [_ev(hms(6, 0)), _ev(hms(6, 0) + 1800)];
      expect(firstEventAfterGap(events, anchorT: hms(4, 0)), isNull);
    });
    test('ignoruje lukę PRZED progiem anchorT', () {
      final events = [_ev(0), _ev(2 * 3600), _ev(2 * 3600 + 1800)];
      expect(firstEventAfterGap(events, anchorT: hms(4, 0)), isNull);
    });
  });

  group('lastEventAtOrBefore', () {
    test('zwraca ostatnie zdarzenie ≤ t, nie bezwzględnie ostatnie w liście', () {
      // Obieg dwuturowy (rano + wieczór, typowe dla szczytów) — dla okna
      // 1. zmiany (koniec 13:00) interesuje nas koniec PORANNEJ tury, nie
      // wieczorny (bezwzględnie ostatni w liście). To dokładnie przypadek,
      // który wcześniej pokazywał zjazd wieczorny na liście "wolnych
      // maszynistów ze szczytów" nawet na 1. zmianie.
      final events = [_ev(hms(6, 0)), _ev(hms(9, 0)), _ev(hms(19, 0)), _ev(hms(21, 0))];
      expect(lastEventAtOrBefore(events, hms(13, 0)), hms(9, 0));
    });
    test('zwraca null, gdy żadne zdarzenie nie mieści się w progu', () {
      final events = [_ev(hms(14, 0))];
      expect(lastEventAtOrBefore(events, hms(13, 0)), isNull);
    });
  });
}
