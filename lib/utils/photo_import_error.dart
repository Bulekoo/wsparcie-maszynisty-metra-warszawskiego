/// Komunikat po nieudanym odczycie zdjęcia przez funkcję `parseRosterPhoto`
/// — wspólny dla importu płachty i grafiku. Czysta funkcja, do testów.
///
/// [permissionDenied] różni się między ekranami (edycja płacht / grafików).
String photoImportErrorMessage({
  required String code,
  required String? message,
  required String permissionDenied,
}) {
  switch (code) {
    case 'unauthenticated':
      return 'Zaloguj się ponownie i spróbuj jeszcze raz';
    case 'permission-denied':
      return permissionDenied;
    case 'not-found':
      return 'Funkcja odczytu zdjęć nie jest jeszcze wdrożona';
    // 'cancelled': tak przeglądarka zgłasza przerwanie odpowiedzi
    // strumieniowej po limicie czasu (patrz callRosterPhotoParser).
    case 'deadline-exceeded':
    case 'cancelled':
      return 'Odczyt trwał zbyt długo — spróbuj z mniejszą liczbą zdjęć';
  }
  final text = message?.trim() ?? '';
  // Gdy błąd zgłasza sama funkcja, komunikat jest opisowy („Model wizyjny
  // odpowiedział błędem (529)") i idzie na ekran bez zmian. Gdy jednak
  // żądanie odrzuci infrastruktura, ZANIM dojdzie do funkcji (wyłączone
  // rozliczenia projektu, awaria usługi), albo połączenie zerwie się w
  // trakcie czekania, biblioteka nie ma treści błędu i wstawia w nią sam kod
  // — na ekranie zostawało gołe „internal", z którego nikt nie wiedział, co
  // się stało ani co zrobić.
  if (text.isEmpty || text.toLowerCase() == code.toLowerCase()) {
    return 'Usługa odczytu zdjęć nie odpowiedziała ($code) — żądanie nie doszło do funkcji albo '
        'połączenie zostało przerwane. Spróbuj ponownie za chwilę; jeśli się powtarza, zgłoś to '
        'administratorowi (do sprawdzenia: logi funkcji i rozliczenia projektu Firebase).';
  }
  return text;
}
