import '../models/relief_break.dart';

/// Okno czasowe planowania przerw dla jednej zmiany — zastępuje osobne,
/// zaszyte na sztywno stałe 2. zmiany, które wcześniej były jedynym
/// wspieranym trybem w `relief_engine.dart`/`relief_schedule_adapter.dart`.
///
/// UWAGA: [end] to REALNY moment przekazania między zmianami (potwierdzony
/// przez maszynistę), NIE godzina z grafiku (`TeamShiftHoursSettings`) — dla
/// 1. zmiany to istotna różnica (grafik mówi 14:00, realne przekazanie już
/// od 13:10, stąd end=13:00 z buforem). Dla 2. zmiany oba są sobie bliskie
/// (grafik 22:00, przekazanie 2→3 już po 20:00), ale i tak liczy się TU
/// zdefiniowany realny próg, nie grafikowy.
class BreakShiftWindow {
  /// Numer zmiany (1 albo 2) — etykieta/identyfikacja, nieużywana w liczeniu.
  final int shiftNumber;
  final String label;

  /// Grafikowy początek zmiany (sekundy od północy).
  final int start;

  /// Realny koniec — moment, po którym maszynista tej zmiany jest już
  /// przekazany kolejnej (patrz komentarz klasy). To jedyny sufit KOŃCA
  /// przerwy: slot, z którego pociąg wraca na stację później, nie istnieje
  /// (patrz `candidateSlots`), bo rezerwowy jechałby już na następnej
  /// zmianie. Pozostałe sufity niżej dotyczą wyłącznie STARTU przerwy.
  final int end;

  /// Twardy dolny próg startu przerwy — sloty wcześniej nie istnieją.
  final int earliest;

  /// Sufit STARTU jedynej/pierwszej (gwarantowanej) przerwy.
  final int latestFirst;

  /// Sufit STARTU specyficznie dla samotnej połówki (§4a krok 4) — może być
  /// równy [latestFirst] (np. 1. zmiana: jeden wspólny sufit dla wszystkiego).
  final int onlyPolLatest;

  /// Sufit STARTU drugiej (dodatkowej, R16) przerwy — szersze okno niż
  /// pierwsza, albo równe, jeśli zmiana nie rozróżnia pierwszej/drugiej.
  final int latestSecond;

  /// Próg "obieg już przejęty na linii bez wykrytej luki wjazdu" — od tego
  /// momentu do [end] liczymy obieg jako `throughShift` (zawsze cała).
  final int reliefOnLine;

  /// Próg wykrywania luki-wjazdu na tę zmianę (gap-detection anchor) —
  /// [firstEventAfterGap] szuka pierwszej luki >60 min PO tym momencie.
  final int entryAnchor;

  /// Fallback wejścia na zmianę, gdy nie wykryto żadnej luki (obieg przejęty
  /// w ruchu, bez przerwy w osi czasu).
  final int defaultEntry;

  const BreakShiftWindow({
    required this.shiftNumber,
    required this.label,
    required this.start,
    required this.end,
    required this.earliest,
    required this.latestFirst,
    required this.onlyPolLatest,
    required this.latestSecond,
    required this.reliefOnLine,
    required this.entryAnchor,
    required this.defaultEntry,
  });

  static int _hms(int h, int m) => h * 3600 + m * 60;

  /// 2. zmiana — wartości bez zmian względem dotychczasowych zaszytych
  /// stałych (`_earliestDefault`/`_onlyPolLatest`/`_latestFirst`/
  /// `_latestSecond`/`_shift2End`/`_reliefOnLine`, dawny próg 12:00 w
  /// `afternoonEntryT`/`_afternoonEntry`) — potwierdzone w tej sesji przez
  /// użytkownika jako realną granicę: przekazanie 2→3 zmiana faktycznie
  /// zaczyna się dopiero po 20:00, stąd latestSecond=20:00 jest już
  /// poprawne i sprawdzone w boju, nie wymaga zmian.
  static final BreakShiftWindow shift2 = BreakShiftWindow(
    shiftNumber: 2,
    label: '2. zmiana',
    start: _hms(14, 0),
    end: _hms(22, 0),
    earliest: _hms(14, 30),
    latestFirst: _hms(18, 20),
    onlyPolLatest: _hms(18, 15),
    latestSecond: _hms(20, 0),
    reliefOnLine: _hms(21, 0),
    entryAnchor: _hms(12, 0),
    defaultEntry: _hms(14, 0),
  );

  /// 1. zmiana — [earliest]/[end]/sufity PODANE WPROST przez maszynistę
  /// (nie wyprowadzone przez analogię proporcji z 2. zmiany): realne
  /// przekazanie 1→2 zmiana zaczyna się już od ok. 13:10 (grafikowe 14:00
  /// TU NIE obowiązuje), więc przerwy muszą się zakończyć najpóźniej o
  /// 13:00 (bufor 10 min) — tego pilnuje [end]; sufity STARTU poniżej są
  /// JEDNYM wspólnym progiem dla pierwszej i ewentualnej drugiej przerwy,
  /// bez dwustopniowego podziału jak w 2. zmianie (slot startujący tuż
  /// przed 13:00 i tak odpada, bo nie zdąży wrócić przed [end]).
  /// [reliefOnLine] i [entryAnchor] są nadal wyprowadzone przez analogię
  /// (end−1:00, start−2:00) — NIE potwierdzone wprost przez użytkownika,
  /// do sanity-checku przy pierwszych realnych użyciach na 1. zmianie.
  static final BreakShiftWindow shift1 = BreakShiftWindow(
    shiftNumber: 1,
    label: '1. zmiana',
    start: _hms(6, 0),
    end: _hms(13, 0),
    earliest: _hms(6, 0),
    latestFirst: _hms(13, 0),
    onlyPolLatest: _hms(13, 0),
    latestSecond: _hms(13, 0),
    reliefOnLine: _hms(12, 0),
    entryAnchor: _hms(4, 0),
    defaultEntry: _hms(6, 0),
  );

  static BreakShiftWindow forShift(int n) => n == 1 ? shift1 : shift2;
}

/// Pierwsze zdarzenie po luce >[minGapSec] w osi czasu obiegu, wypadające o
/// [anchorT] lub później — czyli "wjazd po realnym postoju" (zamiast
/// przejęcia obiegu już w ruchu, bez przerwy). Wspólna prymitywa wydzielona
/// z dwóch niemal identycznych kopii (`afternoonEntryT` w
/// `relief_engine.dart`, `_afternoonEntry` w `relief_schedule_adapter.dart`),
/// które różniły się tylko progiem zaszytym na sztywno pod 2. zmianę
/// (12:00) — każdy caller stosuje własny fallback dla przypadku "brak luki",
/// bo ich semantyka się różni (patrz komentarze przy wywołaniach).
int? firstEventAfterGap(List<StationEvent> events, {int minGapSec = 3600, required int anchorT}) {
  for (var i = 1; i < events.length; i++) {
    if (events[i].t - events[i - 1].t > minGapSec && events[i].t >= anchorT) return events[i].t;
  }
  return null;
}

/// Ostatnie zdarzenie obiegu z t ≤ [t] — czyli "gdzie ten obieg jest w
/// obrębie TEGO okna", w odróżnieniu od [ReliefObieg.lastT] (bezwzględny
/// koniec CAŁEGO dnia obiegu). Kluczowe dla obiegów szczytowych jeżdżących
/// dwoma turami (rano i wieczorem, z długą luką w środku dnia) — na
/// 1. zmianie interesuje nas koniec PORANNEJ tury, nie wieczornej, mimo że
/// to wieczorna jest `lastT`. Współdzielone między adapterem rozkładu
/// (throughShift/koła, patrz `relief_schedule_adapter.dart`) i ekranem
/// generatora (wyświetlany "zjazd wg rozkładu" dla wolnych maszynistów ze
/// szczytów).
int? lastEventAtOrBefore(List<StationEvent> events, int t) {
  int? last;
  for (final e in events) {
    if (e.t <= t) last = e.t;
  }
  return last;
}
