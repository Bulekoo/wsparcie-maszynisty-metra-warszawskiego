# wsparcie-maszynisty-metra-warszawskiego

Aplikacja mobilna (Flutter) wspierająca maszynistów metra w codziennej służbie. Działa w pełni offline (dane lokalnie w SQLite) — kluczowe pod ziemią, gdzie nie ma zasięgu.

## Funkcje

- **Zegar punktualności** — wybór linii (M1/M2), typu dnia i obiegu; automatyczny wybór aktualnego kursu wg godziny i na bieżąco liczone opóźnienie/wyprzedzenie względem rozkładu (z sekundową precyzją).
- **Rozkłady i trasy** — przeglądanie obiegów i pełnych rozkładów przystanków dla wybranej linii i typu dnia.
- **Zgłaszanie usterek/incydentów** — formularz zgłoszeń (kategoria, priorytet, lokalizacja, opis) z lokalną historią.
- **Checklisty** — listy kontrolne przed i po służbie, odhaczane i resetowane codziennie.
- **Logowanie z rolami** (Firebase Auth + Firestore) — maszynista / instruktor / administrator. Nowe konta dostają domyślnie rolę "maszynista"; zmianę roli robi się na razie ręcznie w konsoli Firebase (dokument `users/{uid}`, pole `role`).

- **Rejestrator czujników** (diagnostyka, Android/iOS) — po włączeniu (kafelek „Rejestrator czujników") nagrywa przez całą służbę wszystkie czujniki telefonu: na Androidzie każdy czujnik z `SensorManager` (ruch, obrót, pole magnetyczne, ciśnienie, światło, zbliżeniowy…) oraz poziom dźwięku z mikrofonu (bez zapisu audio), na iOS 5 czujników z `sensors_plus`; do tego nadajniki Bluetooth w pobliżu (zahaszowane) i znaczniki potwierdzeń odjazdu. Nagranie (.zip) udostępnia się z tego ekranu i analizuje skryptem:

  ```bash
  pip install numpy pandas matplotlib
  python3 tool/analyze_sensor_recording.py czujniki_XXXX.zip -o analiza/
  ```

  Wynik: ranking kanałów (który czujnik najpewniej odróżnia odjazd od reszty służby, ile fałszywych alarmów na godzinę), „odcisk odjazdu" i wykresy każdego odjazdu.

## Dane rozkładowe

Rozkłady jazdy (`assets/schedules.json`) pochodzą z rzeczywistych plików operatora: rozkładu "Wakacje 2026" (obiegi dzienne, punkty kontrolne A1–A23 dla M1 i C4–C21 dla M2) oraz osobnych rozkładów jazd nocnych (pełne zatrzymania na każdej stacji, tylko wybrane obiegi w piątki/soboty). Kody stacji przetłumaczono na nazwy na podstawie mapowania potwierdzonego przez operatora.

> Rozkłady mogą się zmieniać — przed użyciem operacyjnym zweryfikuj zgodność z aktualnym, oficjalnym rozkładem. Checklisty pozostają przykładowym szablonem, nie oficjalną procedurą bezpieczeństwa.

## Uruchomienie

```bash
flutter pub get
flutter run
```

Wymaga Flutter SDK (kanał stable). Baza danych aplikacji (SQLite) tworzy się automatycznie przy pierwszym uruchomieniu.

### Firebase

Projekt: `maszynista-metra` (Authentication: Email/Password, Firestore w regionie europe). Konfiguracja (`lib/firebase_options.dart`, `google-services.json`, `GoogleService-Info.plist`) jest już w repo — nowy deweloper nie musi nic dodatkowo konfigurować, tylko mieć dostęp do projektu Firebase (uprawnienia nadaje administrator projektu w konsoli). Reguły bezpieczeństwa Firestore są w `firestore.rules`; po zmianie wdróż je przez:

```bash
firebase deploy --only firestore:rules --project=maszynista-metra
```

### Wersja webowa (do testów)

```bash
dart run sqflite_common_ffi_web:setup   # jednorazowo, jeśli brakuje web/sqlite3.wasm
flutter run -d web-server --web-port 8765
```

Otwórz `http://localhost:8765` w przeglądarce. Dane lokalne (rozkłady, checklisty, zgłoszenia) trzymane są w IndexedDB przez WASM-owy SQLite — działa niezależnie od platformy mobilnej.
