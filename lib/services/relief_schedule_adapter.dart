import 'package:meta/meta.dart';

import '../data/repositories/schedule_repository.dart';
import '../models/relief_break.dart';
import '../models/train_run.dart';
import '../utils/service_day_seconds.dart';
import 'relief_shift_window.dart';

/// Buduje oś czasu obiegów ([ReliefObieg]) z danych rozkładu tej aplikacji
/// (SQLite, już zasilonego z assets/schedules.json), zamiast z osobnego
/// pliku xlsx jak w oryginalnym `metro-relief-planner`. Odtwarza dokładnie
/// tę samą logikę co `src/lib/rozklad.ts` (koła zmiany, wjazd na zmianę,
/// całozmianowość), sparametryzowaną oknem wybranej zmiany ([BreakShiftWindow])
/// zamiast zaszytą na sztywno pod 2. zmianę — patrz komentarze przy
/// poszczególnych funkcjach.
class ReliefScheduleAdapter {
  final _repo = ScheduleRepository();

  /// Statystyka geometrii rozkładu ("ruch pełny"), NIE granica zmiany —
  /// celowo bez zmian dla obu zmian (ma już dwupoziomowy fallback w
  /// [_lapDuration], nie ma potwierdzonego realnego odpowiednika "porannego
  /// szczytu" do podstawienia zamiast niej).
  static const int _fullServiceFrom = 15 * 3600;

  Future<List<ReliefObieg>> buildObiegi({
    required int lineId,
    required String dayType,
    required BreakShiftWindow window,
  }) async {
    final stations = await _repo.getStations(lineId);
    final seqByCode = {for (final s in stations) s.code: s.sequence};
    final obiegNumbers = await _repo.getObiegNumbers(lineId, dayType);

    final result = <ReliefObieg>[];
    for (final summary in obiegNumbers) {
      final runs = await _repo.getRunsForObieg(lineId, dayType, summary.obiegNumber);
      final obieg = buildObiegForTesting(summary.obiegNumber, runs, seqByCode, window);
      if (obieg != null) result.add(obieg);
    }
    return result;
  }

  /// Czy którykolwiek przystanek obiegu ma notatkę o sprzątaniu/odstawieniu
  /// (zamiast zwykłego zjazdu na STP) — dotyczy tylko obiegów S/D.
  bool _hasCleaningNote(List<TrainRun> runs) {
    for (final run in runs) {
      for (final stop in run.stopTimes) {
        if (stop.note != null && stop.note!.toLowerCase().contains('sprz')) return true;
      }
    }
    return false;
  }

  ObiegType _classify(String id) {
    if (id.startsWith('S')) return ObiegType.s;
    if (id.startsWith('D')) return ObiegType.d;
    return ObiegType.full;
  }

  /// Spłaszcza wszystkie kursy obiegu w jedną, monotonicznie rosnącą oś
  /// czasu (sekundy od północy pierwszego kursu) — dodaje 86400 za każdym
  /// razem, gdy kolejny kurs "zawija się" względem poprzedniego (przejście
  /// przez północ między kursami).
  ///
  /// Kursy są tu NAJPIERW układane w kolejności doby rozkładowej (patrz
  /// [serviceDaySeconds]), a nie brane tak, jak przyszły: kurs po północy z
  /// gołą godziną (np. powszedni obieg 5: A23 0:02, isNight=false) ustawiony
  /// na początku listy nie robi żadnego skoku wstecz, więc obieg dostawał
  /// "widmową" turę 0:02–0:40 PRZED realnym wjazdem 5:23, a jego prawdziwy
  /// koniec (~0:40 następnej doby) nie był na końcu osi — generator pokazywał
  /// go na górze listy, a slot podmiany z powrotem po północy nie istniał.
  /// ScheduleRepository sortuje już tak samo; tu pilnujemy tego niezależnie
  /// od ORDER BY, bo cała dalsza logika osi na tej kolejności polega.
  List<({String code, int t, int seq})> _flatten(List<TrainRun> runs, Map<String, int> seqByCode) {
    final out = <({String code, int t, int seq})>[];
    var dayOffset = 0;
    var lastT = -1;
    final indexed = [for (var i = 0; i < runs.length; i++) (index: i, run: runs[i])];
    indexed.sort((a, b) {
      final byTime = _serviceDayStart(a.run).compareTo(_serviceDayStart(b.run));
      // Stabilnie — przy równym starcie zostaje kolejność z repozytorium.
      return byTime != 0 ? byTime : a.index.compareTo(b.index);
    });
    for (final entry in indexed) {
      for (final stop in entry.run.stopTimes) {
        final raw = stop.scheduledSeconds;
        if (raw == null) continue;
        final seq = seqByCode[stop.stationCode];
        if (seq == null) continue;
        var t = raw + dayOffset;
        if (t < lastT - 3600) {
          // zawinięcie przez północ (duży skok wstecz) — dolicz dobę i przelicz
          dayOffset += 86400;
          t = raw + dayOffset;
        }
        out.add((code: stop.stationCode, t: t, seq: seq));
        lastT = t;
      }
    }
    return out;
  }

  /// Start kursu w sekundach doby rozkładowej — z pierwszego realnego
  /// przystanku (tak samo liczy go zegar), z `startSeconds` jako zapasem;
  /// kurs bez żadnej godziny ląduje na końcu (i tak nie da zdarzeń).
  int _serviceDayStart(TrainRun run) {
    for (final stop in run.stopTimes) {
      final raw = stop.scheduledSeconds;
      if (raw != null) return serviceDaySeconds(raw);
    }
    final start = run.startSeconds;
    return start != null ? serviceDaySeconds(start) : 1 << 30;
  }

  /// Publiczne (mimo nazwy sugerującej wewnętrzność żeby nie kusić do
  /// użycia poza testami) tylko dla `@visibleForTesting` — reszta
  /// adaptera zależy od SQLite (`ScheduleRepository`), które nie ma dziś
  /// harnessu testowego w repo (`sqflite_common_ffi` nie jest
  /// dev-dependency); to jedyna DB-niezależna część, więc najcenniejsza do
  /// pokrycia testem — tu właśnie żyje poprawka `throughShift`.
  @visibleForTesting
  ReliefObieg? buildObiegForTesting(
    String id,
    List<TrainRun> runs,
    Map<String, int> seqByCode,
    BreakShiftWindow window,
  ) {
    final flat = _flatten(runs, seqByCode);
    if (flat.isEmpty) return null;

    // Zdarzenia na stacjach przerwowych, z kierunkiem wywnioskowanym z
    // porównania kolejności linii (sequence) z POPRZEDNIM przystankiem na
    // pełnej osi (nie tylko poprzednim zdarzeniem przerwowym) — dokładniej
    // niż poleganie wyłącznie na kolumnach kierunku z arkusza.
    final events = <StationEvent>[];
    for (var i = 0; i < flat.length; i++) {
      final s = BreakStationCode.fromCode(flat[i].code);
      if (s == null) continue;
      ReliefDir? dir;
      if (i > 0 && flat[i].seq != flat[i - 1].seq) {
        dir = flat[i].seq > flat[i - 1].seq ? ReliefDir.mlociny : ReliefDir.kabaty;
      } else if (i + 1 < flat.length && flat[i + 1].seq != flat[i].seq) {
        dir = flat[i + 1].seq > flat[i].seq ? ReliefDir.mlociny : ReliefDir.kabaty;
      }
      if (dir == null) continue; // brak sposobu ustalenia kierunku (odosobniony punkt) — pomiń
      events.add(StationEvent(t: flat[i].t, station: s, dir: dir));
    }
    if (events.isEmpty) return null;
    events.sort((a, b) => a.t.compareTo(b.t));

    final lapSec = _lapDuration(events);
    final shiftEntryT = _shiftStart(events, window);
    final lastT = events.last.t;

    // FIX (przy generalizacji na 1. zmianę): throughShift porównuje OSTATNIE
    // zdarzenie W OBRĘBIE OKNA zmiany (nie bezwzględny koniec CAŁEGO dnia
    // obiegu, jak poprzednio) z window.reliefOnLine. Dla 2. zmiany (kończy
    // się blisko końca dnia obiegu) wynik się nie zmienia; dla 1. zmiany
    // (kończy się w ŚRODKU dnia) porównywanie z bezwzględnym końcem dnia
    // fałszywie oznaczałoby prawie każdy całodobowy obieg jako throughShift.
    final lastInWindow = lastEventAtOrBefore(events, window.end);
    final throughShift = lastInWindow != null && lastInWindow >= window.reliefOnLine;

    final loops = _countLoops(events, lapSec, shiftEntryT, lastT, window, throughShift);

    final type = _classify(id);
    final cleaning = type != ObiegType.full && _hasCleaningNote(runs);

    return ReliefObieg(
      id: id,
      type: type,
      events: events,
      firstT: events.first.t,
      lastT: lastT,
      seqOrder: 0,
      loops: loops,
      lapSec: lapSec,
      throughShift: throughShift,
      shiftEntryT: shiftEntryT,
      cleaning: cleaning,
    );
  }

  /// Wejście na wybraną zmianę (sekundy od północy) — prawdziwy punkt
  /// odniesienia dla R3 (max 6h) i liczenia kół, NIE tylko dolny próg dla
  /// wyświetlanych slotów (inaczej niż permisywny odpowiednik w silniku,
  /// `afternoonEntryT` w relief_engine.dart — tam zły fallback jest
  /// nieszkodliwy, tu wprost wypaczyłby limit 6h). `null`, gdy obieg jest
  /// już w ruchu bez wykrywalnej luki i nie zaczyna dnia po progu
  /// [BreakShiftWindow.entryAnchor] — czyli "przejęty na linii", nie
  /// "wjechał po realnym postoju".
  int? _shiftEntryT(List<StationEvent> ev, BreakShiftWindow window) {
    final gap = firstEventAfterGap(ev, anchorT: window.entryAnchor);
    if (gap != null) return gap;
    if (ev.isNotEmpty && ev.first.t >= window.entryAnchor) return ev.first.t;
    return null;
  }

  int _shiftStart(List<StationEvent> ev, BreakShiftWindow window) =>
      _shiftEntryT(ev, window) ?? window.defaultEntry;

  int? _modeMin(List<int> secs) {
    if (secs.isEmpty) return null;
    final cnt = <int, int>{};
    for (final s in secs) {
      final m = (s / 60).round();
      cnt[m] = (cnt[m] ?? 0) + 1;
    }
    var best = 1 << 30;
    var bestN = -1;
    for (final entry in cnt.entries) {
      if (entry.value > bestN || (entry.value == bestN && entry.key < best)) {
        best = entry.key;
        bestN = entry.value;
      }
    }
    return best;
  }

  /// Czas jednego koła = dominująca wartość odstępu między kolejnymi
  /// odjazdami A1→Młociny w pełnym ruchu popołudniowym (od 15:00); fallback:
  /// dominanta całodobowa, a gdy brak danych — 84 min. Ta sama statystyka
  /// dla obu zmian — patrz komentarz przy [_fullServiceFrom].
  int _lapDuration(List<StationEvent> ev) {
    final a1n = ev.where((e) => e.station == BreakStation.a1 && e.dir == ReliefDir.mlociny).map((e) => e.t).toList()
      ..sort();
    final all = <int>[];
    final pm = <int>[];
    for (var i = 1; i < a1n.length; i++) {
      final g = a1n[i] - a1n[i - 1];
      if (g >= 3 * 3600) continue;
      all.add(g);
      if (a1n[i] >= _fullServiceFrom) pm.add(g);
    }
    final m = _modeMin(pm) ?? _modeMin(all) ?? 84;
    return m * 60;
  }

  /// Koła W OBRĘBIE OKNA WYBRANEJ ZMIANY = przejechany odcinek linii
  /// w jednostkach pełnej pętli (każda półpętla kraniec↔kraniec = 0,5) +
  /// ułamkowe odcinki dojazdu/zjazdu poza krańcem, tylko przy starcie po
  /// realnym postoju (nie przy przejęciu obiegu w ruchu). [throughShift]
  /// (już policzone w [_buildObieg], jedno źródło prawdy — nie duplikujemy
  /// tu warunku) → +∞ bez dalszego liczenia.
  double _countLoops(
    List<StationEvent> ev,
    int lapSec,
    int shiftEntryT,
    int lastT,
    BreakShiftWindow window,
    bool throughShift,
  ) {
    if (throughShift) return double.infinity;
    final handedOverOnLine = _shiftEntryT(ev, window) == null;
    final zjazd = lastT < window.end ? lastT : window.end;
    final seg = ev.where((e) => e.t >= shiftEntryT - 60 && e.t <= zjazd).toList();
    if (seg.length < 2) return 0;
    bool isTerm(BreakStation s) => s == BreakStation.a1 || s == BreakStation.a23;
    final visits = <int>[];
    BreakStation? prevTerm;
    for (final e in seg) {
      if (!isTerm(e.station)) continue;
      if (e.station != prevTerm) {
        visits.add(e.t);
        prevTerm = e.station;
      }
    }
    if (visits.length < 2) return (zjazd - shiftEntryT) / lapSec;
    final full = 0.5 * (visits.length - 1);
    final lead = handedOverOnLine ? 0.0 : (visits.first - seg.first.t) / lapSec;
    final tail = handedOverOnLine ? 0.0 : (seg.last.t - visits.last) / lapSec;
    return full + lead + tail;
  }
}
