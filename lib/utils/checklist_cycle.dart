/// Czy przed otwarciem checklisty "przed jazdą" dla NOWEJ służby trzeba
/// wyzerować dotychczasowe zaznaczenia.
///
/// Zaznaczenia liczą się od [cycleBoundary], która normalnie przesuwa się po
/// udanym zakończeniu służby na tym urządzeniu. Ale służba bywa kończona
/// gdzie indziej (telefon vs web), kończenie potrafi się nie udać (offline),
/// albo aplikacja zostaje zamknięta bez zakończenia — wtedy granica stoi w
/// miejscu, a wczorajsze odhaczenia wchodziłyby do dzisiejszej bramki jako
/// "N/N wykonane" i trafiały do raportu bez żadnego sprawdzenia.
///
/// Sygnałem, że bieżący cykl jest już zużyty, jest służba ROZPOCZĘTA po
/// granicy ([lastShiftStartedAt], zapisywane po udanym startShift): skoro
/// zaczynamy kolejną służbę bez aktywnej, tamta musiała się jakoś skończyć,
/// więc jej zaznaczenia są nieaktualne. Gdy od granicy nikt służby nie zaczął
/// (maszynista odhaczył parę pozycji, wycofał się z bramki i wraca), nic nie
/// zerujemy — to wciąż ta sama, dopiero zaczynana służba.
bool shouldResetChecklistCycleBeforeShiftStart({
  required DateTime cycleBoundary,
  required DateTime? lastShiftStartedAt,
  required bool hasActiveShift,
}) {
  if (hasActiveShift) return false;
  if (lastShiftStartedAt == null) return false;
  return lastShiftStartedAt.isAfter(cycleBoundary);
}
