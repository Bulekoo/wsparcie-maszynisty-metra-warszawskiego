import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/utils/photo_import_error.dart';

String _msg(String code, String? message) =>
    photoImportErrorMessage(code: code, message: message, permissionDenied: 'brak uprawnienia');

void main() {
  test('goły kod zamiast treści (żądanie nie doszło do funkcji) dostaje opis, co się stało i co zrobić', () {
    // Tak wygląda odmowa infrastruktury (np. wyłączone rozliczenia projektu)
    // i zerwane połączenie: biblioteka wstawia w komunikat sam kod.
    for (final message in ['internal', 'INTERNAL', ' internal ', '', null]) {
      final text = _msg('internal', message);
      expect(text, isNot('internal'));
      expect(text, contains('Usługa odczytu zdjęć nie odpowiedziała (internal)'));
      expect(text, contains('Spróbuj ponownie'));
    }
    expect(_msg('unavailable', 'unavailable'), contains('nie odpowiedziała (unavailable)'));
  });

  test('opisowy komunikat samej funkcji idzie na ekran bez zmian', () {
    expect(_msg('internal', 'Model wizyjny odpowiedział błędem (529)'), 'Model wizyjny odpowiedział błędem (529)');
    expect(_msg('invalid-argument', 'Za dużo zdjęć naraz (maks. 6)'), 'Za dużo zdjęć naraz (maks. 6)');
  });

  test('znane kody mają własne komunikaty niezależnie od treści', () {
    expect(_msg('permission-denied', 'x'), 'brak uprawnienia');
    expect(_msg('unauthenticated', null), 'Zaloguj się ponownie i spróbuj jeszcze raz');
    expect(_msg('not-found', 'not-found'), 'Funkcja odczytu zdjęć nie jest jeszcze wdrożona');
    expect(_msg('deadline-exceeded', null), contains('trwał zbyt długo'));
    // Limit czasu odpowiedzi strumieniowej w przeglądarce.
    expect(_msg('cancelled', 'Request was cancelled.'), contains('trwał zbyt długo'));
  });
}
