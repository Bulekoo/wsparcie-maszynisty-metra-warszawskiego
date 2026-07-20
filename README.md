# wsparcie-maszynisty-metra-warszawskiego

Aplikacja mobilna (Flutter) wspierająca maszynistów metra w codziennej służbie. Działa w pełni offline (dane lokalnie w SQLite) — kluczowe pod ziemią, gdzie nie ma zasięgu.

## Funkcje

- **Zegar punktualności** — wybór linii (M1/M2), typu dnia i obiegu; automatyczny wybór aktualnego kursu wg godziny i na bieżąco liczone opóźnienie/wyprzedzenie względem rozkładu (z sekundową precyzją).
- **Rozkłady i trasy** — przeglądanie obiegów i pełnych rozkładów przystanków dla wybranej linii i typu dnia.
- **Zgłaszanie usterek/incydentów** — formularz zgłoszeń (kategoria, priorytet, lokalizacja, opis) z lokalną historią.
- **Checklisty** — listy kontrolne przed i po służbie, odhaczane i resetowane codziennie.

## Dane rozkładowe

Rozkłady jazdy (`assets/schedules.json`) pochodzą z rzeczywistych plików operatora: rozkładu "Wakacje 2026" (obiegi dzienne, punkty kontrolne A1–A23 dla M1 i C4–C21 dla M2) oraz osobnych rozkładów jazd nocnych (pełne zatrzymania na każdej stacji, tylko wybrane obiegi w piątki/soboty). Kody stacji przetłumaczono na nazwy na podstawie mapowania potwierdzonego przez operatora.

> Rozkłady mogą się zmieniać — przed użyciem operacyjnym zweryfikuj zgodność z aktualnym, oficjalnym rozkładem. Checklisty pozostają przykładowym szablonem, nie oficjalną procedurą bezpieczeństwa.

## Uruchomienie

```bash
flutter pub get
flutter run
```

Wymaga Flutter SDK (kanał stable). Baza danych aplikacji (SQLite) tworzy się automatycznie przy pierwszym uruchomieniu.
