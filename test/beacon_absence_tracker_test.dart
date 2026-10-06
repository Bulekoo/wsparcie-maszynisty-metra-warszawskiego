import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/utils/beacon_absence_tracker.dart';

void main() {
  final t0 = DateTime(2026, 10, 7, 12, 0, 0);
  BeaconAbsenceTracker tracker() =>
      BeaconAbsenceTracker(absence: const Duration(seconds: 8), cooldown: const Duration(seconds: 20));

  test('beacon nigdy nie widziany — nigdy nie ma odjazdu', () {
    final t = tracker();
    expect(t.departureAt(t0.add(const Duration(minutes: 5))), isFalse);
  });

  test('jeden słaby odczyt wśród dobrych nie wywołuje odjazdu (pełen peron)', () {
    final t = tracker();
    t.seen(t0);
    // słaby pakiet beacona + pakiety pasażerów w ciągu 300 ms — dawniej
    // "3 nieobecności z rzędu" i fałszywy odjazd
    expect(t.departureAt(t0.add(const Duration(milliseconds: 100))), isFalse);
    expect(t.departureAt(t0.add(const Duration(milliseconds: 200))), isFalse);
    expect(t.departureAt(t0.add(const Duration(milliseconds: 300))), isFalse);
    t.seen(t0.add(const Duration(seconds: 1)));
    expect(t.departureAt(t0.add(const Duration(seconds: 8))), isFalse);
  });

  test('cisza przez pełne okno po ostatnim dobrym odczycie = odjazd, dokładnie raz', () {
    final t = tracker();
    t.seen(t0);
    expect(t.departureAt(t0.add(const Duration(seconds: 7))), isFalse);
    expect(t.departureAt(t0.add(const Duration(seconds: 8))), isTrue);
    // kolejne tyknięcia zegara bez nowego odczytu niczego nie powtarzają
    expect(t.departureAt(t0.add(const Duration(seconds: 9))), isFalse);
    expect(t.departureAt(t0.add(const Duration(minutes: 5))), isFalse);
  });

  test('w nocy bez innych nadajników odjazd też wychodzi (zegar, nie strumień)', () {
    // Dawniej po zniknięciu beacona strumień emitował raz (removeIfGone),
    // licznik stawał na 1 i odjazd nie był wykrywany nigdy.
    final t = tracker();
    t.seen(t0);
    var fired = false;
    for (var s = 1; s <= 10 && !fired; s++) {
      fired = t.departureAt(t0.add(Duration(seconds: s)));
    }
    expect(fired, isTrue);
  });

  test('cooldown blokuje drugie wykrycie tuż po pierwszym, potem znowu działa', () {
    final t = tracker();
    t.seen(t0);
    expect(t.departureAt(t0.add(const Duration(seconds: 8))), isTrue);
    // beacon wrócił (skład cofnął / drugi tor) i zniknął ponownie w cooldownie
    t.seen(t0.add(const Duration(seconds: 10)));
    expect(t.departureAt(t0.add(const Duration(seconds: 18))), isFalse);
    expect(t.departureAt(t0.add(const Duration(seconds: 27))), isFalse);
    expect(t.departureAt(t0.add(const Duration(seconds: 28))), isTrue);
  });

  test('reset zapomina o widzianym beaconie', () {
    final t = tracker();
    t.seen(t0);
    t.reset();
    expect(t.wasSeen, isFalse);
    expect(t.departureAt(t0.add(const Duration(seconds: 30))), isFalse);
  });
}
