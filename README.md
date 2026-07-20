# wsparcie-maszynisty-metra-warszawskiego

Aplikacja mobilna (Flutter) wspierająca maszynistów metra w codziennej służbie. Działa w pełni offline (dane lokalnie w SQLite) — kluczowe pod ziemią, gdzie nie ma zasięgu.

## Funkcje

- **Zegar punktualności** — bieżący czas, godzina odjazdu wg rozkładu dla wybranego przystanku i wyliczone na żywo opóźnienie/wyprzedzenie.
- **Rozkłady i trasy** — przeglądanie linii metra, kursów i pełnych rozkładów przystanków.
- **Zgłaszanie usterek/incydentów** — formularz zgłoszeń (kategoria, priorytet, lokalizacja, opis) z lokalną historią.
- **Checklisty** — listy kontrolne przed i po służbie, odhaczane i resetowane codziennie.

> Dane rozkładów i checklisty w kodzie są przykładowe — przed użyciem operacyjnym należy podmienić je na oficjalne dane i procedury operatora.

## Uruchomienie

```bash
flutter pub get
flutter run
```

Wymaga Flutter SDK (kanał stable). Baza danych aplikacji (SQLite) tworzy się automatycznie przy pierwszym uruchomieniu.
