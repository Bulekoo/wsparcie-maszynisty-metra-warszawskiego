# Plan gruntownej przebudowy Maszynistownika

Zlecenie: 2026-11-28. Zakres: wszystko (architektura, wygląd i obsługa, dane i backend, nowe funkcje).
Tryb: **etapami na `main`** — każdy etap kończy się działającą, przetestowaną i wdrożoną aplikacją, a każdy krok da się cofnąć. Bez pisania od zera i bez jednej wielkiej premiery: aplikacja jest używana w kabinach.

Podstawa: [mapa stanu obecnego](mapa-stanu-obecnego.md) (12 podsystemów + 4 przekroje, HEAD `e291fba`).

## Zasady prowadzenia

1. **Najpierw siatka, potem cięcie.** Żaden ekran-gigant nie jest ruszany, dopóki nie ma testów charakteryzacyjnych, które zapisują jego dzisiejsze zachowanie.
2. **Duże ekrany przebudowujemy „obok", za flagą.** Nowa wersja żyje obok starej; przełączenie i cofnięcie to zmiana flagi, nie wydanie. Zegar punktualności idzie ostatni.
3. **Dane zmieniamy w czterech krokach:** dołóż nowe obok starego → pisz oba → uzupełnij stare dokumenty → dopiero wtedy usuń stare. Stary klient w kieszeni maszynisty nie może przestać działać z dnia na dzień.
4. **Reguły serwera przed kodem klienta.** Każde nowe pole w `users/{uid}` jest od początku nie do ruszenia przez właściciela konta (biała lista — zrobione w `4ae3e4e`).
5. **Jedno wydanie = jedna zmiana odczuwalna dla użytkownika.** Nigdy nie zmieniamy naraz położenia funkcji i jej wyglądu.
6. **Każdy etap:** zielony analyzer i testy, tag wersji, wdrożenie web, notatka co ruszono w danych.

## Etap 0 — Fundament (bez zmiany zachowania)

| # | Co | Stan |
|---|---|---|
| 0.1 | **Stanowiska i uprawnienia** — 12 stanowisk zamiast 4 ról; ekrany i reguły pytają o uprawnienie, nie o stanowisko; „administrator" jako osobna flaga | model na `main` (`3c60de9`), przepięcie w toku |
| 0.2 | Poprawka wykrywania odjazdu bez żyroskopu + ekran „Czujniki urządzenia" (gałąź `ccr-d930f42e`) | scalone (`a980ca1`) |
| 0.3 | Biała lista pól, które użytkownik może zmienić we własnym koncie | na `main` (`4ae3e4e`), **czeka na wdrożenie reguł** |
| 0.4 | CI: GitHub Actions — analyze + testy + kompilacja web na każdy push | do zrobienia |
| 0.5 | Tag bazowy, numer wersji i skrót commita widoczne w aplikacji | do zrobienia |
| 0.6 | Bramka wersji (`settings/app.minClientBuild`) + `schemaVersion` w nowo zapisywanych dokumentach | do zrobienia |
| 0.7 | Szwy testowe: wstrzykiwany zegar (`Now`), pakiety zależności dla ekranów-gigantów, baza SQLite w testach (`sqflite_common_ffi`) + test migracji, testy reguł na emulatorze | do zrobienia |
| 0.8 | Ostrzejsze linty (`unawaited_futures`, `cancel_subscriptions`, `strict-casts`…) — po jednej regule, osobnymi commitami | do zrobienia |
| 0.9 | Planer web pod kontrolę wersji (bez danych osobowych), kopia `ZASADY*.md` do `docs/`; zamrożenie reguł w `engine.ts` | do zrobienia |
| 0.10 | Sprzątanie: stare gałęzie `claude/*`, worktree, PR #2; rejestrator czujników (PR #3) do archiwum | wymaga zgody właściciela |

## Etap 1 — Spójny wygląd bez zmiany układu

- `lib/theme/`: jeden motyw, tokeny semantyczne (punktualność, ważność, linie M1/M2, ostrzeżenia), odstępy, promienie — zamiast 347 twardych kolorów i 155 rozmiarów czcionek.
- Biblioteka komponentów w `lib/widgets/`: baner stanu, widoki ładowanie/błąd/pusto z „Spróbuj ponownie", jeden snackbar z polskimi komunikatami błędów, dialog potwierdzenia, układ formularza.
- Przeniesienie ok. 40 prostych ekranów na komponenty (najpierw administracyjne).
- Słownik pojęć: „służba" (okres pracy w aplikacji) vs „zmiana" (I/II/III z płachty); jedna nazwa numeru służbowego.
- Kryterium odbioru każdego ekranu: cele dotyku ≥ 48 px, tekst operacyjny ≥ 16 px, status nigdy samym kolorem.

## Etap 2 — Klucze domenowe i bezpieczne zapisy

- Jeden moduł kluczy: `ServiceDate` (doba rozkładowa do 3:00 — także dla płacht), `EvidenceNumber` (zawsze znormalizowany), `RunKey`, kod obieg+pociąg.
- Płachty dnia zapisywane w transakcji (wzorem grafiku) — koniec z nadpisywaniem cudzych zmian.
- `appUser` jako strumień na żywo: zmiana stanowiska, blokada i autoryzacje docierają do działającej aplikacji.
- Jeden kanał zapisów offline (uogólniony outbox z lokalnie nadawanymi id): zgłoszenia, start i koniec służby działają bez zasięgu.
- SQLite: numerowane migracje, jedna wersja schematu, stabilny klucz kursu.

## Etap 3 — Rozcięcie ekranów-gigantów

Dla każdego: testy charakteryzacyjne → kontroler ze stanem i logiką → małe widgety → stara wersja usuwana po przejechaniu służby na nowej.

Kolejność wg stosunku ryzyka do istniejącej ochrony:

1. **Generator przerw** (1550 linii; silnik już pokryty testami) — plan utrwalany i współdzielony, silnik jako czysty pakiet bez zegara ściennego.
2. **Sytuacja ruchowa** (1068) — silnik pozycji pociągów poza `build()`.
3. **Ekran główny** (1338) — 10 odpowiedzialności do rozdzielenia.
4. **Płachty** (2530 + 509) — jeden komponent tablicy, stany ładowania i błędu.
5. **Zegar punktualności** (3366; 18 odpowiedzialności w jednym `State`, 20 serwisów) — na końcu, za flagą.

## Etap 4 — Nowa powłoka: aplikacja wg stanowiska

- Router z nazwanymi trasami (linki i „Wstecz" w przeglądarce), dolny pasek / szyna boczna zamiast ściany 15–20 kafelków.
- Ekran „Dziś" dopasowany do stanowiska: maszynista widzi służbę, płachtę „zmieniam → ja → zmieni mnie", zamknięcia; Mistrz Płacht — płachtę i generator; Dyspozytor Metra — sytuację ruchową; warsztat — książki pokładowe.
- Stan służby jako duża karta z przyciskiem, nie ikona 18 px; wylogowanie z potwierdzeniem.
- Przez pierwsze tygodnie stara siatka kafelków zostaje pod spodem jako „Wszystkie funkcje".

## Etap 5 — Kabina: zegar i czujniki

- Tryb kabinowy zegara: czarne tło, odchyłka jako największy element, pas potwierdzenia ≥ 96 px, obsługa jedną ręką.
- Jedna warstwa czujników: jeden kanał natywny, jeden właściciel skanu BLE, strumień zdarzeń odjazdu; fuzja beacon + akcelerometr.
- Rejestrator czujników (z PR #3) jako wtyczka do tej warstwy.

## Etap 6 — Dane docelowe i backend

- Osoba jako encja `people/{nrEwidencyjny}`; płachty i grafik wskazują osobę numerem, nie napisem.
- Płachta: nagłówek + podkolekcje drużyn i dziennika zmian.
- Służba jako nagłówek + surowe zdarzenia; raport jako widok.
- Cloud Functions: kasowanie kont Auth, utrzymanie `login_lookup`, retencja starych potwierdzeń, powiadomienia push.
- Crashlytics i jeden globalny pasek błędu.
- Jeden silnik przerw (Dart); planer web wygaszony po testach parytetu.

## Etap 7 — Nowe funkcje

Mój grafik z eksportem do kalendarza · przewijanie Sytuacji ruchowej w czasie · raport służby PDF · push o zamknięciach i ograniczeniach · numer składu z QR/NFC · powtórki egzaminu rozłożone w czasie.

## Otwarte decyzje właściciela

- Tabela „stanowisko → uprawnienia" (propozycja w `lib/models/capability.dart`).
- Czy Instruktor zachowuje edycję płacht i grafików, gdy pojawią się Mistrz Płacht i Mistrz Grafików.
- Kto poza administratorem aplikacji może zakładać konta i nadawać stanowiska.
- Rejestrator czujników: archiwum teraz i wchłonięcie w Etapie 5 (domyślnie) czy wariant minimalny wcześniej.
- Obcy, niezacommitowany log `GUARD_CHECKPOINT_v2` w `functions/index.js`.
