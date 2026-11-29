# Testy reguł Firestore i Storage

Testy `firestore.rules` i `storage.rules` na lokalnym emulatorze. Sprawdzają,
że reguły stosują model stanowisk i uprawnień dokładnie tak, jak `UserAccess`
w Darcie (`lib/models/capability.dart`).

Niczego nie wdrażają i niczego nie dotykają w produkcji: projekt `demo-*`
istnieje wyłącznie w emulatorze.

## Uruchamianie

Jednorazowo:

```sh
npm --prefix rules-tests install
```

Reguły Firestore (z katalogu głównego repozytorium):

```sh
JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home \
  firebase emulators:exec --only firestore --project demo-maszynista \
  "npm --prefix rules-tests test"
```

Reguły Firestore i Storage razem (`storage.rules` sięga do Firestore, więc
potrzebne są oba emulatory):

```sh
JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home \
  firebase emulators:exec --only firestore,storage --project demo-maszynista \
  "npm --prefix rules-tests test"
```

Przy samym `--only firestore` testy Storage są pomijane, a nie zaliczane —
w wyniku widać linię `storage.rules: pliki grafików # SKIP emulator Storage
nie działa`. Cały przebieg trwa ok. pół minuty (86 testów Firestore, 15
Storage).

Emulator potrzebuje Javy 11+; podana ścieżka to JDK 21 z Homebrew.

## Co jest sprawdzane

`firestore.test.js`:

- **(a)** każde z 12 stanowisk wykonuje cały katalog operacji (ok. 130, każda
  kolekcja z reguł) i dostaje „wolno" wtedy i tylko wtedy, gdy stanowisko ma
  dane uprawnienie w tabeli — w kształcie dokumentu zapisywanym przez
  aplikację i z samym polem `position`;
- administrator aplikacji (flaga `isAdmin`) może wszystko, niezależnie od
  stanowiska; nikt bez flagi nie rusza zarządzania aplikacją;
- **(b)** konta sprzed stanowisk (samo pole `role`) dostają pod nowymi
  regułami te same odpowiedzi co pod regułami sprzed zmiany — test różnicowy
  z `fixtures/firestore.before-positions.rules`;
- **(c)** użytkownik nie zmieni sobie `position` / `isAdmin` /
  `extraCapabilities` / `role` / `approved`, a zmieni telefon i resztę pól z
  białej listy;
- **(d)** `extraCapabilities` oraz dawne `canUseBreakPlanner` / `isBetaTester`
  działają; zepsute wartości pól nie dają dostępu;
- **(e)** niezalogowany i niezatwierdzony — nic poza własnym profilem.

`storage.test.js`: pliki grafików wgrywa i kasuje wyłącznie administrator
(flaga `isAdmin` albo dawne `role == 'administrator'`), czyta każdy
zalogowany.

## Jak to jest zbudowane

- `support.js` — katalog operacji i „wyrocznia": niezależnie zapisane, co
  POWINNO być dozwolone dla danego dokumentu użytkownika. Tabela
  „stanowisko → uprawnienia" nie ma tu własnej kopii — jest wycinana z bloku
  `position-capabilities` w `firestore.rules`. Zgodności tego bloku z Dartem
  pilnuje `test/position_capabilities_rules_test.dart` (`flutter test`).
- `fixtures/firestore.before-positions.rules` — reguły z commita `4ae3e4e`,
  zamrożone. Nie poprawiać: to punkt odniesienia dla testu (b).

## Po zmianie reguł albo tabeli uprawnień

1. Zmiana w `kPositionCapabilities` → `flutter test
   test/position_capabilities_rules_test.dart` wypisze gotowy blok do
   wklejenia w `firestore.rules`.
2. Nowa kolekcja albo zmieniony warunek w regułach → dopisać operacje do
   katalogu w `support.js` (z warunkiem z wyroczni).
3. Uruchomić testy z tego pliku, dopiero potem wdrażać reguły.

## Gdyby testy zawisły albo padły z „test timed out"

Najpierw sprawdzić, czy komputer nie zasnął w trakcie: uśpienie zatrzymuje
i emulator, i testy, a po wybudzeniu przebieg ma już przekroczony limit
czasu (120 s na test). Tak wyglądały wszystkie „zawieszenia" przy pisaniu
tych testów — `pmset -g log` pokazywał uśpienie co do sekundy w miejscu,
gdzie stawał log emulatora. Przy dłuższej nieobecności uruchamiać przez
`caffeinate -i firebase emulators:exec …`.

Testy rozmawiają z emulatorem przez SDK „lite" (osobne żądanie HTTP na każdą
operację), a nie przez `env.authenticatedContext(uid).firestore()`: pełne
SDK przy równoległych odczytach zrywało strumień Listen w emulatorze
(„Failed to frame message", potem „client is offline"). Szczegóły w
komentarzach w `support.js`.
