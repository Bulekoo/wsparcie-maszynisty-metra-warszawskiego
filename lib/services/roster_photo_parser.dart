import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';

/// Wywołuje funkcję chmurową `parseRosterPhoto` (odczyt płachty albo grafiku
/// ze zdjęć) i zwraca jej wynik.
///
/// W przeglądarce wywołanie idzie STRUMIENIOWO. Odczyt trwa zwykle 60–110 s
/// (grafik dłużej), a Safari zrywa żądanie, na które przez 60 s nie przyszedł
/// ani jeden bajt — funkcja kończyła wtedy pracę poprawnie (status 200 po
/// 77 s w logach), ale odpowiedź trafiała w zamknięte połączenie, a na
/// ekranie zostawało gołe „internal". Przy wywołaniu strumieniowym biblioteka
/// funkcji sama wysyła co 30 s sygnał podtrzymania (`heartbeatSeconds`,
/// domyślne ustawienie onCall), więc połączenie nie stoi bezczynnie i limit
/// przeglądarki się nie włącza. Sama funkcja nie wymaga żadnej zmiany.
///
/// Poza przeglądarką (iOS, Android) zostaje zwykłe wywołanie: natywne
/// biblioteki honorują podany [timeout] i nie mają tego limitu.
Future<Object?> callRosterPhotoParser({
  required Map<String, dynamic> payload,
  required Duration timeout,
  bool? streaming,
  FirebaseFunctions? functions,
}) async {
  final fns = functions ?? FirebaseFunctions.instanceFor(region: 'europe-west1');
  if (!(streaming ?? kIsWeb)) {
    final callable = fns.httpsCallable('parseRosterPhoto', options: HttpsCallableOptions(timeout: timeout));
    return (await callable.call<Object?>(payload)).data;
  }

  final callable = fns.httpsCallable(
    'parseRosterPhoto',
    // Strumień w przeglądarce nie używa `timeout`, tylko sygnału przerwania —
    // bez niego zawieszone połączenie czekałoby bez końca.
    options: HttpsCallableOptions(timeout: timeout, webAbortSignal: TimeLimit(timeout)),
  );
  await for (final event in callable.stream<Object?, Object?>(payload)) {
    // Funkcja nie wysyła wyników cząstkowych; interesuje nas tylko wynik
    // końcowy (sygnały podtrzymania nie docierają tu jako zdarzenia).
    if (event is Result<Object?, Object?>) return event.result.data;
  }
  throw StateError('parseRosterPhoto zakończyła odpowiedź strumieniową bez wyniku');
}
