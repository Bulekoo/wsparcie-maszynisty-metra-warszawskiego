/// Zamienia "gołą" godzinę zegarową (sekundy od północy, tak jak zapisuje ją
/// [DepartureConfirmation.actualSeconds] albo `PunctualityClockScreen._nowSeconds`
/// — bez daty, zawija się o północy) na sekundy względem [referenceStart]
/// (pełny znacznik czasu, np. timestamp pierwszej próbki czujnika ruchu).
/// Przejście przez północ traktujemy tak samo jak reszta apki dla jazd
/// nocnych: wynik ujemny oznacza "przed referenceStart w tej samej dobie
/// zegarowej", więc dodajemy 24h.
int wallSecondsRelativeTo(DateTime referenceStart, int wallSeconds) {
  final startWallSeconds = referenceStart.hour * 3600 + referenceStart.minute * 60 + referenceStart.second;
  var elapsed = wallSeconds - startWallSeconds;
  if (elapsed < 0) elapsed += 86400;
  return elapsed;
}
