/// Czysta logika wykrywania odjazdu po zniknięciu beacona — patrz
/// BeaconDetectionService, który karmi ją odczytami i tyka zegarem.
///
/// Liczy się CZAS od ostatniego dobrego odczytu, nie liczba "pustych"
/// emisji strumienia skanowania. Poprzednia wersja zliczała emisje: przy
/// `continuousUpdates` flutter_blue_plus emituje całą listę po KAŻDYM
/// pakiecie reklamowym dowolnego urządzenia, więc na pełnym peronie jeden
/// słaby odczyt beacona plus trzy pakiety z telefonów pasażerów (ułamek
/// sekundy) dawały "3 nieobecności z rzędu" i fałszywy odjazd — a w nocy,
/// bez innych nadajników, po zniknięciu beacona strumień emitował raz i
/// odjazd nie był wykrywany nigdy. Zegar nie ma żadnego z tych problemów.
class BeaconAbsenceTracker {
  BeaconAbsenceTracker({required this.absence, required this.cooldown});

  /// Ile ciszy od ostatniego dobrego odczytu uznajemy za odjazd.
  final Duration absence;

  /// Minimalny odstęp między kolejnymi wykryciami (czas przejazdu szlaku).
  final Duration cooldown;

  DateTime? _lastSeenAt;
  DateTime? _lastTrigger;

  bool get wasSeen => _lastSeenAt != null;

  /// Dobry odczyt beacona (RSSI powyżej progu) w chwili [at].
  void seen(DateTime at) => _lastSeenAt = at;

  /// Czy w chwili [now] należy zgłosić odjazd. Zwraca true dokładnie raz na
  /// zniknięcie — po zgłoszeniu beacon musi zostać zobaczony ponownie, żeby
  /// kolejne zniknięcie mogło coś wywołać.
  bool departureAt(DateTime now) {
    final seen = _lastSeenAt;
    if (seen == null) return false;
    if (now.difference(seen) < absence) return false;
    final last = _lastTrigger;
    if (last != null && now.difference(last) < cooldown) return false;
    _lastTrigger = now;
    _lastSeenAt = null;
    return true;
  }

  void reset() {
    _lastSeenAt = null;
  }
}
