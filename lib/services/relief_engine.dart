import '../models/relief_break.dart';
import 'relief_shift_window.dart';
import 'relief_stations.dart';

/// Silnik doboru przerw — pełny port zasad z `metro-relief-planner`
/// (ZASADY.md R1–R20, `src/lib/engine.ts`), łącznie z dokładnym
/// optymalizatorem (dopasowanie dwudzielne w stylu Kuhna z relokacją +
/// przeszukiwanie z nawrotami), nie tylko zachłanną strategią awaryjną.
/// Okna czasowe (kiedy przerwa może się zacząć/skończyć) pochodzą z
/// [BreakShiftWindow] — patrz [window] — nie są już zaszyte na sztywno pod
/// 2. zmianę.
class PlanOptions {
  /// Okno czasowe wybranej zmiany (1 albo 2) — patrz [BreakShiftWindow].
  final BreakShiftWindow window;
  /// Ręczne nadpisanie globalnego dolnego progu startu przerwy; domyślnie
  /// [BreakShiftWindow.earliest] wybranego okna.
  final int? earliestOverride;
  final Map<BreakStation, int> earliestByStation;
  final Map<String, int> earliestByObieg;
  /// Ręcznie wymuszony rodzaj przerwy dla obiegu (klucz = id); brak = auto.
  final Map<String, BreakKind> forcedKinds;
  final Map<String, bool> throughShiftOverride;
  final Map<String, int> entry2ndByObieg;
  /// R20: bufor na przeskok na drugi peron (minuty).
  final int xferBufferMin;
  /// "Nie zaczynaj od szczytów" — szczyt woli późniejszy slot (miękko).
  final bool peaksNotFirst;
  /// Ziarno losowości do tie-breaków optymalizatora — każda wartość daje
  /// INNĄ, równie dobrą kombinację (ta sama minimalna liczba downgrade'ów).
  final int seed;
  /// WEWNĘTRZNE — wspólny deadline (ms epoch) na całą rekurencję nawrotu
  /// cięcia, żeby łączny czas planu był ograniczony. Ustawiany automatycznie.
  final int? deadline;

  const PlanOptions({
    required this.window,
    this.earliestOverride,
    this.earliestByStation = const {},
    this.earliestByObieg = const {},
    this.forcedKinds = const {},
    this.throughShiftOverride = const {},
    this.entry2ndByObieg = const {},
    this.xferBufferMin = kXferBufferMin,
    this.peaksNotFirst = false,
    this.seed = 0,
    this.deadline,
  });

  int get earliest => earliestOverride ?? window.earliest;

  PlanOptions withForced(Map<String, BreakKind> more, {int? deadline}) => PlanOptions(
        window: window,
        earliestOverride: earliestOverride,
        earliestByStation: earliestByStation,
        earliestByObieg: earliestByObieg,
        forcedKinds: {...forcedKinds, ...more},
        throughShiftOverride: throughShiftOverride,
        entry2ndByObieg: entry2ndByObieg,
        xferBufferMin: xferBufferMin,
        peaksNotFirst: peaksNotFirst,
        seed: seed,
        deadline: deadline ?? this.deadline,
      );
}

int _hms(int h, int m) => h * 3600 + m * 60;
const int _maxContinuous = 6 * 3600; // R3: max 6h bez przerwy — stała BHP, ta sama dla obu zmian

/// Bezwzględne minimum między KAŻDĄ parą podmian tego samego rezerwowego,
/// gdy NIE trzeba przechodzić na drugi peron (ten sam kierunek po
/// przekazaniu, albo krańcówka A1/A23) — fizycznie nie da się oddać
/// pociągu o np. 17:00 i o dokładnie 17:00 wsiąść w kolejny, nawet na tym
/// samym peronie (chwila na zejście/wejście). Gdy kierunek się zmienia,
/// patrz [_kMinCrossPlatformSec] — ten próg tu jest za mały.
const int _kMinHandoverSec = 60;

/// Minimum między KOŃCEM wcześniejszej i POCZĄTKIEM późniejszej podmiany
/// TEGO SAMEGO rezerwowego, gdy kierunek się zmienia (musi przejść na drugi
/// peron, nie krańcówka A1/A23) — potwierdzone przez maszynistę: samo
/// przekazanie pociągu to [_kMinHandoverSec], ale doliczywszy PRZEJŚCIE
/// CAŁEGO PERONU razem to realnie 2–3 min; górna granica potwierdzonego
/// zakresu przyjęta tu jako twardy próg (zaokrąglenie w górę, bezpieczniej).
/// To twardy zakaz (silnik nigdy nie zaplanuje ciaśniej), nie tylko
/// ostrzeżenie — w odróżnieniu od [kXferBufferMin] (5 min, R20/crossTrack),
/// które tylko FLAGUJE ⚠ podmiany ciaśniejsze niż 5 min mimo spełnienia tego
/// twardego minimum.
const int _kMinCrossPlatformSec = 3 * 60;

/// Wymagany odstęp (s) między KOŃCEM wcześniejszej i POCZĄTKIEM późniejszej
/// podmiany tego samego rezerwowego na stacji [station]: zwykłe
/// [_kMinHandoverSec], albo [_kMinCrossPlatformSec] gdy [laterDir] różni się
/// od kierunku, w którym rezerwowy faktycznie kończy poprzednią podmianę
/// ([earlierKind]/[earlierDir] — patrz [returnsOppositeTrack]) — pociąg
/// jadący DALEJ w tym samym kierunku i tak wymusza kolejność wsiadania, więc
/// nie trzeba nigdzie iść. Krańcówki (A1/A23) nigdy nie liczą się jako
/// przeskok — pociąg i tak tam zawraca na tym samym peronie.
int _requiredGapSec(BreakStation station, BreakKind earlierKind, ReliefDir earlierDir, ReliefDir laterDir) {
  if (station == BreakStation.a1 || station == BreakStation.a23) return _kMinHandoverSec;
  final handover = returnsOppositeTrack(earlierKind) ? earlierDir.opposite : earlierDir;
  return laterDir != handover ? _kMinCrossPlatformSec : _kMinHandoverSec;
}

/// Czy dwie podmiany TEGO SAMEGO rezerwowego na stacji [station] są za
/// blisko siebie w czasie — patrz [_requiredGapSec]. Kolejność (która jest
/// "wcześniejsza") wyznaczana tu z czasów startu, nie z góry zakładana przez
/// wywołującego.
bool _tooClose(
  BreakStation station,
  int aS,
  int aE,
  BreakKind aKind,
  ReliefDir aDir,
  int bS,
  int bE,
  BreakKind bKind,
  ReliefDir bDir,
) {
  final aFirst = aS <= bS;
  final gap = _requiredGapSec(station, aFirst ? aKind : bKind, aFirst ? aDir : bDir, aFirst ? bDir : aDir);
  final earlyEnd = aFirst ? aE : bE;
  final lateStart = aFirst ? bS : aS;
  return lateStart < earlyEnd + gap;
}
const int _startTolerance = 15 * 60;
const int _dirPenalty = 6 * 60;
const int _a11CalaPenalty = 12 * 3600; // scarcity: odepchnij całe z A11, gdy są połówki do zrobienia
const double _polLateLoops = 3.5;
const double _peakNotFirstLoops = 4.5;
const double _secondFullMinLoops = 4.5;
const int _a1MobileMaxJobs = 1; // R17
const int _unlimited = 1 << 20;
final int _spacingPolowki = _hms(2, 30);

/// Preferowany tor (kierunek) podmiany na stacji — miękkie (R2 towarzyszące
/// decyzje projektowe oryginału): A1/A7 → Kabaty, A18/A23 → Młociny,
/// A11 → oba tory bez preferencji.
final Map<BreakStation, ReliefDir> _dirPref = {
  BreakStation.a1: ReliefDir.kabaty,
  BreakStation.a7: ReliefDir.kabaty,
  BreakStation.a18: ReliefDir.mlociny,
  BreakStation.a23: ReliefDir.mlociny,
};

/// Rodzaje brane pod uwagę automatycznie: TYLKO cała → połówka. Godzinka
/// i szczeniak to wyłącznie ręczny wybór w edytorze (większe ryzyko/wysiłek
/// planistyczny, patrz komentarz w oryginalnym engine.ts).
const List<BreakKind> _autoKinds = [BreakKind.cala, BreakKind.polowka];

/// Wjazd na wybraną zmianę: pierwsze zdarzenie po luce >60 min (po progu
/// [BreakShiftWindow.entryAnchor]), inaczej pierwsze zdarzenie obiegu —
/// permisywny fallback (w przeciwieństwie do adaptera rozkładu, gdzie brak
/// wykrytej luki ma inne, ściślejsze znaczenie, patrz tam), bo tu służy
/// tylko jako dolny próg dla kandydatów na sloty, nie jako fakt "kiedy
/// maszynista realnie zaczął".
int afternoonEntryT(ReliefObieg o, BreakShiftWindow window) {
  final e = o.events;
  return firstEventAfterGap(e, anchorT: window.entryAnchor) ?? (e.isNotEmpty ? e[0].t : 0);
}

class Slot {
  final BreakStation station;
  final ReliefDir dir;
  final int startT;
  final BreakKind kind;
  final int durationMin;

  const Slot({
    required this.station,
    required this.dir,
    required this.startT,
    required this.kind,
    required this.durationMin,
  });

  int get endT => startT + durationMin * 60;
}

/// Sloty kandydujące dla obiegu i rodzaju przerwy — długość liczona
/// z REALNEGO rozkładu (rezerwowy zajęty od wejścia w obieg do faktycznego
/// powrotu pociągu na tę stację). "cała" = następne minięcie tej samej
/// stacji w TYM SAMYM kierunku (pełna pętla); połówka/szczeniak/godzinka =
/// najbliższe minięcie w PRZECIWNYM kierunku (pół pętli / krótki nawrót).
List<Slot> candidateSlots(
  ReliefObieg o,
  BreakKind kind,
  int Function(BreakStation) floorAt,
  int latest, {
  required BreakShiftWindow window,
}) {
  final ae = afternoonEntryT(o, window);
  final sameDir = kind == BreakKind.cala;
  final out = <Slot>[];
  for (var i = 0; i < o.events.length; i++) {
    final ev = o.events[i];
    final floor = floorAt(ev.station);
    if (ev.t < (floor > ae ? floor : ae) || ev.t > latest) continue;
    if (!stationSupports(ev.station, kind, ev.dir)) continue;
    var returnT = -1;
    for (var j = i + 1; j < o.events.length; j++) {
      final e2 = o.events[j];
      if (e2.station == ev.station && (sameDir ? e2.dir == ev.dir : e2.dir != ev.dir)) {
        returnT = e2.t;
        break;
      }
    }
    if (returnT < 0) continue; // pociąg nie wraca już na tę stację (zjazd) — niemożliwe
    // Sufity okna ([latest] i jego źródła w BreakShiftWindow) ograniczają
    // tylko START przerwy; KONIEC musi zmieścić się przed realnym
    // przekazaniem między zmianami ([BreakShiftWindow.end]) — inaczej
    // rezerwowy prowadzi pociąg już w czasie następnej zmiany, a maszynista
    // wracający z przerwy nie ma go komu oddać. Na 2. zmianie sufity startu
    // (18:20/20:00) i tak zostawiają na to zapas, ale na 1. zmianie wszystkie
    // sufity = end = 13:00, więc bez tego cała z 12:52 kończyła się o 14:16.
    if (returnT > window.end) continue;
    out.add(Slot(
      station: ev.station,
      dir: ev.dir,
      startT: ev.t,
      kind: kind,
      durationMin: ((returnT - ev.t) / 60).round(),
    ));
  }
  return out;
}

/// Wszystkie dopuszczalne sloty obiegu (wszystkie rodzaje) — do ręcznej
/// edycji w UI. Okno = godziny pracy maszynisty na wybranej zmianie
/// [driverStart, opts.window.end].
List<Slot> feasibleSlots(ReliefObieg o, {required PlanOptions opts}) {
  final driverStart = opts.entry2ndByObieg[o.id] ?? o.shiftEntryT;
  final all = <Slot>[];
  for (final kind in kBreakDowngradeOrder) {
    all.addAll(candidateSlots(o, kind, (_) => driverStart, opts.window.end, window: opts.window));
  }
  all.sort((a, b) {
    final byStart = a.startT.compareTo(b.startT);
    if (byStart != 0) return byStart;
    return b.durationMin.compareTo(a.durationMin);
  });
  return all;
}

class _Job {
  final int s;
  final int e;
  final String obiegId;
  final BreakKind kind;
  final ReliefDir dir;
  const _Job(this.s, this.e, this.obiegId, this.kind, this.dir);
}

class _RState {
  final Reserve ref;
  double loadMin = 0;
  double loadEq = 0;
  int count = 0;
  final List<_Job> jobs = [];
  final int cap;

  _RState(this.ref, this.cap);

  BreakStation get station => ref.station;

  bool freeAt(int s, int e, {required BreakKind kind, required ReliefDir dir}) =>
      !jobs.any((j) => _tooClose(station, j.s, j.e, j.kind, j.dir, s, e, kind, dir));
}

_RState? _pickReserve(List<_RState> rs, Slot slot) {
  final endSec = slot.endT;
  final eligible = rs.where((r) =>
      !r.ref.blocked &&
      !r.ref.manualOnly &&
      r.station == slot.station &&
      r.freeAt(slot.startT, endSec, kind: slot.kind, dir: slot.dir) &&
      (r.ref.availFrom == null || slot.startT >= r.ref.availFrom!) &&
      (r.ref.availTo == null || endSec <= r.ref.availTo!) &&
      fitsLoad(r.loadEq, slot.kind) &&
      r.count < r.cap).toList();
  if (eligible.isEmpty) return null;
  // Pakowanie: dobijamy już pracujących (max wykorzystanie), zostawiając
  // świeżych rezerwowych wolnych na trudniejsze, późniejsze obiegi.
  eligible.sort((a, b) {
    final byLoad = b.loadMin.compareTo(a.loadMin);
    if (byLoad != 0) return byLoad;
    return b.count.compareTo(a.count);
  });
  return eligible.first;
}

int _mask32(int x) => x & 0xFFFFFFFF;
int _mul32(int a, int b) => _mask32(a * b);

/// PRNG mulberry32 — deterministyczny (ten sam seed → ten sam ciąg), do
/// wariantowania kolejności prób w optymalizatorze (opts.seed).
class _Mulberry32 {
  int _a;
  _Mulberry32(int seed) : _a = _mask32(seed);
  double next() {
    _a = _mask32(_a + 0x6d2b79f5);
    var t = _mul32(_a ^ (_a >> 15), 1 | _a);
    t = _mask32((t + _mul32(t ^ (t >> 7), 61 | t)) ^ t);
    return _mask32(t ^ (t >> 14)) / 4294967296.0;
  }
}

int _minInt(int a, int b) => a < b ? a : b;

class _Place {
  final Slot slot;
  final int dg; // 0 = docelowy rodzaj, 1 = downgrade (cała obsłużona połówką)
  const _Place(this.slot, this.dg);
}

class _AJob {
  final String oid;
  final int s;
  final int e;
  final Slot slot;
  const _AJob(this.oid, this.s, this.e, this.slot);
}

class _Pick {
  final ReliefObieg o;
  final Slot slot;
  final String rid;
  const _Pick(this.o, this.slot, this.rid);
}

/// Główny algorytm planowania przerw (patrz komentarz na górze pliku).
/// [opts] jest teraz wymagane (musi nieść [PlanOptions.window]) — nie ma
/// już bezpiecznego domyślnego okna czasowego do zgadnięcia.
ReliefPlan planBreaks(List<ReliefObieg> obiegi, List<Reserve> reserves, {required PlanOptions opts}) {
  if (reserves.every((r) => r.blocked)) {
    return ReliefPlan(assignments: const {}, unassigned: obiegi.map((o) => o.id).toList());
  }

  // DEADLINE wspólny dla całej rekurencji (nawrót cięcia) — łączny czas
  // planu ograniczony (~450 ms start), żeby UI zostało płynne.
  final planDeadline = opts.deadline ?? (DateTime.now().millisecondsSinceEpoch + 450);
  final window = opts.window;

  int stationEarliest(BreakStation s) => opts.earliestByStation[s] ?? opts.earliest;
  int floorOf(ReliefObieg o, BreakStation s) => opts.earliestByObieg[o.id] ?? stationEarliest(s);

  var reserveA11ForPolowki = false;
  int scarcity(Slot s) => (reserveA11ForPolowki && s.kind == BreakKind.cala && s.station == BreakStation.a11) ? _a11CalaPenalty : 0;
  int dirPenalty(Slot s) => (_dirPref[s.station] != null && s.dir != _dirPref[s.station]) ? _dirPenalty : 0;
  int score(Slot s) {
    final over = s.startT - stationEarliest(s.station) - _startTolerance;
    return scarcity(s) + dirPenalty(s) + (over > 0 ? over : 0);
  }

  final forced = opts.forcedKinds;
  bool isThrough(ReliefObieg o) => opts.throughShiftOverride[o.id] ?? o.throughShift;
  double effLoops(ReliefObieg o) => isThrough(o) ? double.infinity : o.loops;
  double loopKey(ReliefObieg o) => effLoops(o).isFinite ? effLoops(o) : 1e9;

  String? rollingA1Id;
  for (final r in reserves) {
    if (r.station == BreakStation.a1 && r.rolling && !r.blocked) {
      rollingA1Id = r.id;
      break;
    }
  }
  int capOf(Reserve r) => r.maxJobs ?? (r.id == rollingA1Id ? _a1MobileMaxJobs : _unlimited);

  final eligible = obiegi.where((o) => !forced.containsKey(o.id) && !isThrough(o) && o.loops.isFinite).toList()
    ..sort((a, b) {
      final byLoops = a.loops.compareTo(b.loops);
      if (byLoops != 0) return byLoops;
      return a.firstT.compareTo(b.firstT);
    });
  final capacity = reserves.fold<double>(0, (s, r) {
    if (r.blocked || r.id == rollingA1Id) return s;
    final c = capOf(r);
    return s + (c < kMaxReserveLoadEq ? c : kMaxReserveLoadEq);
  });
  final autoPolowka = <String>{};
  double eqDemand() => obiegi.fold<double>(
      0, (s, o) => s + ((forced[o.id] == BreakKind.polowka || autoPolowka.contains(o.id)) ? 0.5 : 1));
  for (final o in eligible) {
    if (eqDemand() <= capacity) break;
    autoPolowka.add(o.id);
  }
  reserveA11ForPolowki = autoPolowka.isNotEmpty || forced.values.any((k) => k == BreakKind.polowka);
  BreakKind dk(ReliefObieg o) => forced[o.id] ?? (autoPolowka.contains(o.id) ? BreakKind.polowka : BreakKind.cala);

  int latestFirstOf(ReliefObieg o) {
    final byShift = o.shiftEntryT + _maxContinuous;
    return window.latestFirst < byShift ? window.latestFirst : byShift;
  }

  final enoughReserves = reserves.where((r) => !r.blocked).length >= 10;
  bool isPeakLate(ReliefObieg o) => opts.peaksNotFirst && effLoops(o).isFinite && effLoops(o) < _peakNotFirstLoops;

  ({int Function(BreakStation) floor, int hi}) coverWindow(ReliefObieg o, BreakKind kind) {
    if (kind == BreakKind.polowka) {
      final polLo = (enoughReserves && effLoops(o) >= _polLateLoops) ? o.shiftEntryT + o.lapSec : 0;
      final hi = latestFirstOf(o) < window.onlyPolLatest ? latestFirstOf(o) : window.onlyPolLatest;
      return (floor: (s) => (floorOf(o, s) > polLo ? floorOf(o, s) : polLo), hi: hi);
    }
    return (floor: (s) => floorOf(o, s), hi: latestFirstOf(o));
  }

  List<Slot> autoSlots(ReliefObieg o, BreakKind kind, int Function(BreakStation) floor, int hi) => candidateSlots(
        o,
        kind,
        floor,
        hi,
        window: window,
      ).where((s) => !(s.kind == BreakKind.cala && s.station == BreakStation.a11)).toList();

  /// "Nie zaczynaj od szczytów" (opts.peaksNotFirst): szczyt woli PÓŹNIEJSZY
  /// slot, żeby wczesne sloty zajmowały długodystansowcy/całozmianowi.
  int Function(Slot, Slot) slotComparator(ReliefObieg o) => isPeakLate(o)
      ? (a, b) => b.startT.compareTo(a.startT)
      : (a, b) => score(a).compareTo(score(b));

  int kindRank(ReliefObieg o) => dk(o) == BreakKind.cala ? 0 : 1;
  int criticalRank(ReliefObieg o) => (isThrough(o) || !o.loops.isFinite) ? 0 : 1;
  int typeRank(ReliefObieg o) => o.type == ObiegType.s ? 0 : (o.type == ObiegType.full ? 1 : 2);
  int numOf(String id) {
    final digits = id.replaceAll(RegExp(r'\D'), '');
    return digits.isEmpty ? 0 : (int.tryParse(digits) ?? 0);
  }

  int slotCount(ReliefObieg o) {
    var n = 0;
    var started = false;
    for (final k in _autoKinds) {
      if (k == dk(o)) started = true;
      if (!started) continue;
      final cw = coverWindow(o, k);
      n += autoSlots(o, k, cw.floor, cw.hi).length;
    }
    return n;
  }

  final order = [...obiegi]..sort((a, b) {
      var c = kindRank(a) - kindRank(b);
      if (c != 0) return c;
      c = criticalRank(a) - criticalRank(b);
      if (c != 0) return c;
      c = loopKey(b).compareTo(loopKey(a));
      if (c != 0) return c;
      c = slotCount(a) - slotCount(b);
      if (c != 0) return c;
      c = a.lastT.compareTo(b.lastT);
      if (c != 0) return c;
      c = typeRank(a) - typeRank(b);
      if (c != 0) return c;
      return numOf(a.id).compareTo(numOf(b.id));
    });

  final rs = reserves.map((r) => _RState(r, capOf(r))).toList();
  final assignments = <String, List<BreakAssignment>>{};
  final driverFreeAt = <String, int>{};
  final unassigned = <String>[];

  void commit(ReliefObieg o, Slot slot, _RState r, {bool manual = false}) {
    r.jobs.add(_Job(slot.startT, slot.endT, o.id, slot.kind, slot.dir));
    r.loadMin += slot.durationMin;
    r.loadEq += slot.kind.calaEq;
    r.count += 1;
    (assignments[o.id] ??= []).add(BreakAssignment(
      obiegId: o.id,
      station: slot.station,
      dir: slot.dir,
      startT: slot.startT,
      kind: slot.kind,
      durationMin: slot.durationMin,
      reserveId: r.ref.id,
      manual: manual,
    ));
    driverFreeAt[o.id] = slot.endT;
  }

  List<BreakKind> kindsFrom(BreakKind start) => _autoKinds.sublist(_autoKinds.indexOf(start));

  bool tryAssign(ReliefObieg o, {bool allowA11Cala = false}) {
    final after = driverFreeAt[o.id] ?? 0;
    for (final kind in kindsFrom(dk(o))) {
      final cw = coverWindow(o, kind);
      final src = allowA11Cala
          ? candidateSlots(o, kind, cw.floor, cw.hi, window: window)
          : autoSlots(o, kind, cw.floor, cw.hi);
      final slots = src.where((s) => s.startT >= after).toList()..sort(slotComparator(o));
      if (slots.isEmpty) continue;
      for (final slot in slots) {
        final r = _pickReserve(rs, slot);
        if (r != null) {
          commit(o, slot, r);
          return true;
        }
      }
      return false;
    }
    return false;
  }

  bool tryCover(ReliefObieg o) {
    final after = driverFreeAt[o.id] ?? 0;
    for (final kind in kindsFrom(dk(o))) {
      final cw = coverWindow(o, kind);
      final slots = autoSlots(o, kind, cw.floor, cw.hi).where((s) => s.startT >= after).toList()
        ..sort(slotComparator(o));
      for (final slot in slots) {
        final r = _pickReserve(rs, slot);
        if (r != null) {
          commit(o, slot, r);
          return true;
        }
      }
    }
    return false;
  }

  void fallbackBrak(ReliefObieg o) {
    Slot? fb;
    for (final kind in kindsFrom(dk(o))) {
      final cw = coverWindow(o, kind);
      final sorted = autoSlots(o, kind, cw.floor, cw.hi)..sort((a, b) => score(a).compareTo(score(b)));
      if (sorted.isNotEmpty) {
        fb = sorted.first;
        break;
      }
    }
    if (fb != null) {
      assignments[o.id] = [
        BreakAssignment(
          obiegId: o.id,
          station: fb.station,
          dir: fb.dir,
          startT: fb.startT,
          kind: fb.kind,
          durationMin: fb.durationMin,
        ),
      ];
    }
    unassigned.add(o.id);
  }

  // 0. PINY — wymuszone obiegi do podmiany przez rezerwowego (po kolei, na jego stacji).
  for (final r in rs) {
    if (r.ref.blocked) continue;
    for (final pinId in r.ref.pins) {
      final o = obiegi.where((x) => x.id == pinId).firstOrNull;
      if (o == null) continue;
      final after = driverFreeAt[o.id] ?? 0;
      var done = false;
      for (final kind in kindsFrom(dk(o))) {
        final slots = candidateSlots(o, kind, (s) => floorOf(o, s), window.latestSecond, window: window)
            .where((s) => s.station == r.station && s.startT >= after)
            .toList()
          ..sort((a, b) => score(a).compareTo(score(b)));
        for (final slot in slots) {
          if (r.freeAt(slot.startT, slot.endT, kind: slot.kind, dir: slot.dir) &&
              fitsLoad(r.loadEq, slot.kind) &&
              r.count < r.cap) {
            commit(o, slot, r, manual: true);
            done = true;
            break;
          }
        }
        if (done) break;
      }
    }
  }

  // 1*. OPTYMALIZATOR (dopasowanie dwudzielne w stylu Kuhna z relokacją +
  // przeszukiwanie z nawrotami). Cel: ZERO downgrade'ów — każdy obieg
  // dostaje docelowy rodzaj (dk). Sukces ⇒ pełne, maksymalne obciążenie
  // rezerwowych. Porażka/niewykonalność/budżet ⇒ zachłanna strategia
  // wielofazowa niżej (dawne 1./1b./1c.).
  final vary = opts.seed != 0;
  final rng = _Mulberry32(opts.seed);
  final resKey = {for (final r in rs) r.ref.id: (vary ? rng.next() : 0.0)};

  bool optimizeExact() {
    final toAssign = order.where((o) => !(assignments[o.id]?.isNotEmpty ?? false)).toList();
    final place = <String, List<_Place>>{};
    for (final o in toAssign) {
      final after = driverFreeAt[o.id] ?? 0;
      final arr = <_Place>[];
      final kc = dk(o);
      final cw = coverWindow(o, kc);
      final src = kc == BreakKind.cala
          ? candidateSlots(o, kc, cw.floor, cw.hi, window: window)
          : autoSlots(o, kc, cw.floor, cw.hi);
      for (final s in src) {
        if (s.startT >= after) arr.add(_Place(s, 0));
      }
      // DOWNGRADE (cała→połówka) jako opcja tylko dla obiegów < 4,5 koła —
      // długodystansowców silnik nigdy nie ścina (sprawiedliwość wg kół).
      if (kc == BreakKind.cala && effLoops(o) < 4.5) {
        final cw2 = coverWindow(o, BreakKind.polowka);
        for (final s in autoSlots(o, BreakKind.polowka, cw2.floor, cw2.hi)) {
          if (s.startT >= after) arr.add(_Place(s, 1));
        }
      }
      arr.sort((a, b) {
        if (a.dg != b.dg) return a.dg - b.dg;
        if (isPeakLate(o)) return b.slot.startT.compareTo(a.slot.startT);
        return score(a.slot).compareTo(score(b.slot));
      });
      if (arr.isEmpty) return false;
      place[o.id] = arr;
    }
    final vars = [...toAssign]..sort((a, b) => place[a.id]!.length.compareTo(place[b.id]!.length));
    final jobs = <String, List<_Job>>{};
    final load = <String, double>{};
    final cnt = <String, int>{};
    for (final r in rs) {
      jobs[r.ref.id] = List.of(r.jobs);
      load[r.ref.id] = r.loadEq;
      cnt[r.ref.id] = r.count;
    }
    final byStation = <BreakStation, List<_RState>>{};
    for (final r in rs) {
      if (!r.ref.blocked && !r.ref.manualOnly) (byStation[r.station] ??= []).add(r);
    }
    List<_RState> elig(Slot slot) => (byStation[slot.station] ?? const <_RState>[])
        .where((r) =>
            (r.ref.availFrom == null || slot.startT >= r.ref.availFrom!) &&
            (r.ref.availTo == null || slot.endT <= r.ref.availTo!))
        .toList();
    bool free(String rid, int s, int e, BreakStation station, BreakKind kind, ReliefDir dir) =>
        !jobs[rid]!.any((j) => _tooClose(station, j.s, j.e, j.kind, j.dir, s, e, kind, dir));
    bool canTake(_RState r, Slot slot) =>
        load[r.ref.id]! + slot.kind.calaEq <= kMaxReserveLoadEq + 1e-6 &&
        cnt[r.ref.id]! < r.cap &&
        free(r.ref.id, slot.startT, slot.endT, r.station, slot.kind, slot.dir);

    // FAST PATH — pełne dopasowanie BEZ downgrade (augmenting paths / Kuhn).
    // Naiwny B&B nie znajduje upakowania przy zerowym luzie bez inkumbenta;
    // dopasowanie z nawrotami szuka każdemu obiegowi jego docelowego
    // rodzaju, w razie kolizji RELOKUJĄC już przypisane (rekurencyjnie).
    bool tryFullMatch() {
      if (opts.deadline != null) return false; // wywołanie zagnieżdżone (nawrót) — pomijamy, nie mnożymy kosztu
      if (rs.any((r) => r.jobs.isNotEmpty)) return false; // piny/preassign — model lokalny nie odda obciążenia
      final zeroPlace = <String, List<Slot>>{};
      for (final o in toAssign) {
        final z = place[o.id]!.where((p) => p.dg == 0).map((p) => p.slot).toList();
        if (z.isEmpty) return false;
        zeroPlace[o.id] = z;
      }
      final capN = {
        for (final r in rs) r.ref.id: (r.cap < kMaxReserveLoadEq.toInt() ? r.cap : kMaxReserveLoadEq.toInt()),
      };
      bool availOk(_RState r, Slot s) =>
          (r.ref.availFrom == null || s.startT >= r.ref.availFrom!) &&
          (r.ref.availTo == null || s.endT <= r.ref.availTo!);
      var mnodes = 0;
      const perTry = 120000;
      var asg = <String, List<_AJob>>{};
      final xfm = opts.xferBufferMin * 60;

      bool crossTight(_AJob a, _AJob b, BreakStation station) {
        if (xfm <= 0 || station == BreakStation.a1 || station == BreakStation.a23) return false;
        final x = a.s <= b.s ? a : b;
        final y = a.s <= b.s ? b : a;
        final handover = returnsOppositeTrack(x.slot.kind) ? x.slot.dir.opposite : x.slot.dir;
        return y.slot.dir != handover && y.s - x.e > 0 && y.s - x.e <= xfm;
      }

      bool augment(String oid, Set<String> moving, int depth) {
        mnodes++;
        if (mnodes > perTry || depth > toAssign.length + 2) return false;
        moving.add(oid);
        for (final slot in zeroPlace[oid]!) {
          final s = slot.startT;
          final e = slot.endT;
          final nb = _AJob(oid, s, e, slot);
          for (final r in byStation[slot.station] ?? const <_RState>[]) {
            final rid = r.ref.id;
            if (!availOk(r, slot)) continue;
            final cur = asg[rid] ?? const <_AJob>[];
            final conflicts = cur
                .where((j) =>
                    _tooClose(r.ref.station, j.s, j.e, j.slot.kind, j.slot.dir, s, e, slot.kind, slot.dir) ||
                    crossTight(j, nb, r.ref.station))
                .toList();
            if (conflicts.any((c) => moving.contains(c.oid))) continue;
            if (cur.length - conflicts.length + 1 > (capN[rid] ?? 0)) continue;
            final cset = conflicts.toSet();
            final saved = {for (final e2 in asg.entries) e2.key: List<_AJob>.of(e2.value)};
            asg[rid] = [...cur.where((j) => !cset.contains(j)), nb];
            var ok = true;
            for (final c in conflicts) {
              if (!augment(c.oid, moving, depth + 1)) {
                ok = false;
                break;
              }
            }
            if (ok) return true;
            asg = saved;
          }
        }
        return false;
      }

      final baseMRV = [...toAssign]..sort((a, b) => zeroPlace[a.id]!.length.compareTo(zeroPlace[b.id]!.length));
      final rngM = _Mulberry32(opts.seed ^ 0x9e3779b9);
      const restarts = 400;
      final matchDeadline = _minInt(planDeadline, DateTime.now().millisecondsSinceEpoch + 150);
      for (var attempt = 0; attempt < restarts; attempt++) {
        if (DateTime.now().millisecondsSinceEpoch > matchDeadline) break;
        mnodes = 0;
        asg = {for (final r in rs) r.ref.id: <_AJob>[]};
        final ord = baseMRV.toList();
        if (attempt > 0 || vary) {
          for (var i = ord.length - 1; i > 0; i--) {
            final j = (rngM.next() * (i + 1)).floor();
            final tmp = ord[i];
            ord[i] = ord[j];
            ord[j] = tmp;
          }
        }
        var full = true;
        for (final o in ord) {
          if (!augment(o.id, <String>{}, 0)) {
            full = false;
            break;
          }
        }
        if (full) {
          for (final entry in asg.entries) {
            for (final a in entry.value) {
              commit(obiegi.firstWhere((x) => x.id == a.oid), a.slot, rs.firstWhere((x) => x.ref.id == entry.key));
            }
          }
          return true;
        }
      }
      return false;
    }

    if (tryFullMatch()) return true;

    // Minimalny downgrade osiągalny dla obiegu w bieżącym stanie (∞ = nie
    // ma gdzie go obsadzić → ten branch prowadzi do BRAK).
    double minDg(ReliefObieg o) {
      var m = double.infinity;
      for (final p in place[o.id]!) {
        if (p.dg >= m) continue;
        if (elig(p.slot).any((r) => canTake(r, p.slot))) m = p.dg.toDouble();
      }
      return m;
    }

    var nodes = 0;
    var aborted = false;
    const nodeBudget = 4000000;
    const stallNodes = 4000;
    const noIncumbentBail = 20000;
    var bestCost = double.infinity;
    List<_Pick>? bestChosen;
    var lastImprove = 0;
    final cur = <_Pick>[];

    void dfs(int i, double dgSoFar) {
      if (aborted) return;
      nodes++;
      if (nodes > nodeBudget ||
          (bestChosen != null && nodes - lastImprove > stallNodes) ||
          (bestChosen == null && nodes > noIncumbentBail) ||
          ((nodes & 1023) == 0 && DateTime.now().millisecondsSinceEpoch > planDeadline)) {
        aborted = true;
        return;
      }
      if (dgSoFar >= bestCost) return;
      if (i == vars.length) {
        bestCost = dgSoFar;
        bestChosen = cur.toList();
        lastImprove = nodes;
        return;
      }
      var lb = dgSoFar;
      for (var j = i; j < vars.length; j++) {
        final m = minDg(vars[j]);
        if (!m.isFinite) return;
        lb += m;
        if (lb >= bestCost) return;
      }
      final o = vars[i];
      for (final p in place[o.id]!) {
        if (dgSoFar + p.dg >= bestCost) break;
        final e = p.slot.endT;
        final cands = elig(p.slot).where((r) => canTake(r, p.slot)).toList()
          ..sort((a, b) {
            final byLoad = load[b.ref.id]!.compareTo(load[a.ref.id]!);
            if (byLoad != 0) return byLoad;
            return resKey[a.ref.id]!.compareTo(resKey[b.ref.id]!);
          });
        var emptyTried = false;
        for (final r in cands) {
          final rid = r.ref.id;
          if (jobs[rid]!.isEmpty) {
            if (emptyTried) continue;
            emptyTried = true;
          }
          jobs[rid]!.add(_Job(p.slot.startT, e, o.id, p.slot.kind, p.slot.dir));
          load[rid] = load[rid]! + p.slot.kind.calaEq;
          cnt[rid] = cnt[rid]! + 1;
          cur.add(_Pick(o, p.slot, rid));
          dfs(i + 1, dgSoFar + p.dg);
          cur.removeLast();
          jobs[rid]!.removeLast();
          load[rid] = load[rid]! - p.slot.kind.calaEq;
          cnt[rid] = cnt[rid]! - 1;
          if (aborted) return;
        }
      }
    }

    dfs(0, 0);
    final sol = bestChosen;
    if (sol == null) return false;
    for (final pick in sol) {
      commit(pick.o, pick.slot, rs.firstWhere((x) => x.ref.id == pick.rid));
    }
    return true;
  }

  if (!optimizeExact()) {
    // 1. POKRYCIE — kolejność faz jak u pomocnika instruktora (§4a): (1) całe
    // poza A11 (2) dedykowane połówki na A11 (3) nadmiar całych na A11.
    final pendingCala = <ReliefObieg>[];
    for (final o in order) {
      if (dk(o) != BreakKind.cala || (assignments[o.id]?.isNotEmpty ?? false)) continue;
      if (!tryAssign(o)) pendingCala.add(o);
    }
    for (final o in order) {
      if (dk(o) == BreakKind.cala || (assignments[o.id]?.isNotEmpty ?? false)) continue;
      if (tryAssign(o)) continue;
      if (tryCover(o)) continue;
      fallbackBrak(o);
    }
    for (final o in pendingCala) {
      if (assignments[o.id]?.isNotEmpty ?? false) continue;
      if (tryAssign(o)) continue;
      if (tryAssign(o, allowA11Cala: true)) continue;
      if (tryCover(o)) continue;
      fallbackBrak(o);
    }
  }

  // 1b. PASS NAPRAWCZY (eviction 1-poziomowy): dla BRAK-obiegu spróbuj
  // zwolnić rezerwowego, przenosząc jego dotychczasową podmianę gdzie indziej.
  void removeJob(_RState r, BreakAssignment a) {
    r.jobs.removeWhere((j) => j.s == a.startT && j.e == a.endT && j.obiegId == a.obiegId);
    r.loadMin -= a.durationMin;
    r.loadEq -= a.kind.calaEq;
    r.count -= 1;
  }

  bool placeElsewhere(ReliefObieg o2, _RState avoidR, int aS, int aE) {
    final cw = coverWindow(o2, dk(o2));
    final slots = candidateSlots(o2, dk(o2), cw.floor, cw.hi, window: window)
      ..sort((a, b) => score(a).compareTo(score(b)));
    for (final slot in slots) {
      final sE = slot.endT;
      final r = _pickReserve(rs, slot);
      if (r != null && !(r == avoidR && slot.startT < aE && aS < sE)) {
        commit(o2, slot, r);
        return true;
      }
    }
    return false;
  }

  bool repair(ReliefObieg o) {
    final kind = dk(o);
    final cw = coverWindow(o, kind);
    final sorted = candidateSlots(o, kind, cw.floor, cw.hi, window: window)
      ..sort((a, b) => score(a).compareTo(score(b)));
    for (final so in sorted) {
      final soE = so.endT;
      for (final r in rs) {
        if (r.station != so.station || r.ref.blocked || r.ref.manualOnly) continue;
        if (r.ref.availFrom != null && so.startT < r.ref.availFrom!) continue;
        if (r.ref.availTo != null && soE > r.ref.availTo!) continue;
        if (!fitsLoad(r.loadEq, so.kind) || r.count >= r.cap) continue;
        final overlap =
            r.jobs.where((j) => _tooClose(r.station, j.s, j.e, j.kind, j.dir, so.startT, soE, so.kind, so.dir)).toList();
        if (overlap.length != 1) continue;
        final ov = overlap.first;
        final o2 = obiegi.where((x) => x.id == ov.obiegId).firstOrNull;
        if (o2 == null) continue;
        final a2 = (assignments[o2.id] ?? []).where((a) => a.startT == ov.s && a.reserveId == r.ref.id).firstOrNull;
        if (a2 == null || a2.manual || (assignments[o2.id]?.length ?? 0) != 1) continue;

        removeJob(r, a2);
        assignments[o2.id] = [];
        final prevFree = driverFreeAt[o2.id];
        driverFreeAt.remove(o2.id);
        if (placeElsewhere(o2, r, so.startT, soE)) {
          final rr = _pickReserve(rs, so);
          if (rr != null) {
            commit(o, so, rr);
            return true;
          }
          return false;
        }
        // przywróć stan o2
        assignments[o2.id] = [a2];
        r.jobs.add(_Job(a2.startT, a2.endT, a2.obiegId, a2.kind, a2.dir));
        r.loadMin += a2.durationMin;
        r.loadEq += a2.kind.calaEq;
        r.count += 1;
        if (prevFree != null) driverFreeAt[o2.id] = prevFree;
      }
    }
    return false;
  }

  for (final id in [...unassigned]) {
    final o = obiegi.where((x) => x.id == id).firstOrNull;
    if (o == null) continue;
    if ((assignments[id] ?? []).any((a) => a.reserveId != null)) continue;
    final fallback = assignments[id];
    assignments[id] = [];
    if (repair(o)) {
      unassigned.remove(id);
    } else {
      assignments[id] = fallback ?? [];
    }
  }

  // 1c. NAWRÓT "cięcie wg kół" (R9 + sprawiedliwość): jeśli mimo wszystko
  // został BRAK, tniemy kolejnego najmniej-kołowego z jeszcze-całych na
  // połówkę i planujemy od nowa (głębokość ograniczona liczbą całych).
  final brakNow = obiegi.where((o) => !(assignments[o.id] ?? []).any((a) => a.reserveId != null)).length;
  if (brakNow > 0) {
    ReliefObieg? nextCut;
    for (final o in eligible) {
      if (autoPolowka.contains(o.id)) continue;
      if (dk(o) != BreakKind.cala) continue;
      nextCut = o;
      break;
    }
    if (nextCut != null) {
      final retry = planBreaks(obiegi, reserves,
          opts: opts.withForced({nextCut.id: BreakKind.polowka}, deadline: planDeadline));
      final retryBrak = obiegi.where((o) => !(retry.assignments[o.id] ?? []).any((a) => a.reserveId != null)).length;
      if (retryBrak < brakNow) return retry;
    }
  }

  // 2. R16 — drugie przerwy dopiero po obsadzeniu wszystkich na pierwszą.
  bool hasBrak() => obiegi.any((o) => !(assignments[o.id] ?? []).any((a) => a.reserveId != null));

  bool addSecond(ReliefObieg o, BreakKind kind, int target) {
    final cur = assignments[o.id];
    if (cur == null || cur.isEmpty || cur.length >= kMaxBreaksPerObieg) return false;
    if (cur.any((a) => a.reserveId == null)) return false;
    final after = driverFreeAt[o.id] ?? 0;
    final slots = autoSlots(o, kind, (s) => floorOf(o, s), window.latestSecond).where((s) => s.startT >= after).toList()
      ..sort((a, b) => (a.startT - target).abs().compareTo((b.startT - target).abs()));
    for (final slot in slots) {
      final r = _pickReserve(rs, slot);
      if (r != null) {
        commit(o, slot, r);
        return true;
      }
    }
    return false;
  }

  int targetEq(_RState r) {
    final c = r.cap;
    return c < kMaxReserveLoadEq ? c : kMaxReserveLoadEq.toInt();
  }

  void moveJob(BreakAssignment a, _RState from, _RState to, void Function(BreakAssignment updated) onUpdate) {
    removeJob(from, a);
    to.jobs.add(_Job(a.startT, a.endT, a.obiegId, a.kind, a.dir));
    to.loadMin += a.durationMin;
    to.loadEq += a.kind.calaEq;
    to.count += 1;
    onUpdate(a.copyWith(reserveId: () => to.ref.id));
  }

  void rebalanceStations() {
    final groups = <BreakStation, List<_RState>>{};
    for (final r in rs) {
      if (r.ref.blocked || r.ref.manualOnly) continue;
      (groups[r.station] ??= []).add(r);
    }
    for (final group in groups.values) {
      var moved = true;
      var guard = 0;
      while (moved && guard++ < 1000) {
        moved = false;
        // r.count < r.cap dopilnowuje twardego limitu LICZBY podmian (np.
        // maxJobs=1) niezależnie od loadEq — bez tego reżim rebalansu (który
        // patrzy tylko na loadEq) mógłby dołożyć DRUGĄ przerwę rezerwowemu
        // ograniczonemu do jednej, jeśli jego pierwsza przerwa miała
        // ułamkowe obciążenie (połówka/godzinka/szczeniak < 1.0) i loadEq
        // formalnie nie osiągnęło jeszcze targetEq. R17 (rezerwa ruchowa A1)
        // tego nie ujawniał, bo A1 oferuje wyłącznie całe (loadEq zawsze
        // 1.0) — ujawnia się dopiero przy maxJobs=1 na innej stacji.
        final fillCandidates = group.where((r) => r.loadEq + 1e-6 < targetEq(r) && r.count < r.cap).toList()
          ..sort((a, b) => b.loadEq.compareTo(a.loadEq));
        if (fillCandidates.isEmpty) break;
        final fill = fillCandidates.first;
        final donors = group.where((r) => r != fill && r.loadEq > 1e-6).toList()
          ..sort((a, b) => a.loadEq.compareTo(b.loadEq));
        for (final donor in donors) {
          var did = false;
          for (final j in [...donor.jobs]) {
            final arr = assignments[j.obiegId];
            if (arr == null || arr.length != 1) continue;
            final a = arr[0];
            if (a.reserveId != donor.ref.id || a.manual) continue;
            final e = a.endT;
            if (!fill.freeAt(a.startT, e, kind: a.kind, dir: a.dir) ||
                !fitsLoad(fill.loadEq, a.kind) ||
                fill.count >= fill.cap) {
              continue;
            }
            if (fill.ref.availFrom != null && a.startT < fill.ref.availFrom!) continue;
            if (fill.ref.availTo != null && e > fill.ref.availTo!) continue;
            moveJob(a, donor, fill, (updated) => assignments[j.obiegId] = [updated]);
            moved = did = true;
            break;
          }
          if (did) break;
        }
      }
    }
  }

  bool roomLeft() => rs.any((r) => !r.ref.blocked && !r.ref.manualOnly && r.loadEq + 1e-6 < targetEq(r));

  if (!hasBrak()) {
    rebalanceStations();
    var progA = true;
    while (progA && roomLeft()) {
      progA = false;
      for (final o in order) {
        if (effLoops(o) >= _secondFullMinLoops) continue;
        final cur = assignments[o.id];
        if (cur == null || cur.length != 1 || cur.any((a) => a.reserveId == null)) continue;
        if (addSecond(o, BreakKind.polowka, cur[0].startT + _spacingPolowki)) progA = true;
      }
    }
    var progB = true;
    while (progB && roomLeft()) {
      progB = false;
      for (final o in order) {
        if (effLoops(o) < _secondFullMinLoops) continue;
        final cur = assignments[o.id];
        if (cur == null || cur.length != 1 || cur.any((a) => a.reserveId == null)) continue;
        final target = cur[0].startT + _spacingPolowki;
        if (addSecond(o, BreakKind.cala, target) || addSecond(o, BreakKind.polowka, target)) progB = true;
      }
    }
  }

  // R20b — uwzględnij bufor przy rozplanowaniu: gdy kolejna podmiana
  // rezerwowego wymaga ciasnego przeskoku na drugi peron, przesuń ją na
  // inny slot TEGO SAMEGO obiegu (ta sama stacja/rodzaj/rezerwowy), który
  // poszerza okno — bez zmiany obciążenia/pokrycia. Best-effort: gdy nie ma
  // wolnego slotu rozwiązującego ciasnotę, zostaje (oznaczona ⚠ niżej).
  final xfer = opts.xferBufferMin * 60;
  if (xfer > 0) {
    final byRes = <String, List<BreakAssignment>>{};
    for (final list in assignments.values) {
      for (final a in list) {
        if (a.reserveId != null) (byRes[a.reserveId!] ??= []).add(a);
      }
    }
    for (final jobs in byRes.values) {
      jobs.sort((a, b) => a.startT.compareTo(b.startT));
      for (var i = 1; i < jobs.length; i++) {
        final prev = jobs[i - 1];
        final cur = jobs[i];
        final next = i + 1 < jobs.length ? jobs[i + 1] : null;
        if (cur.station == BreakStation.a1 || cur.station == BreakStation.a23 || cur.manual) continue;
        final handoverDir = returnsOppositeTrack(prev.kind) ? prev.dir.opposite : prev.dir;
        final prevEnd = prev.endT;
        if (!(cur.dir != handoverDir && cur.startT - prevEnd <= xfer)) continue;
        final o = obiegi.where((x) => x.id == cur.obiegId).firstOrNull;
        if (o == null || (assignments[o.id]?.length ?? 0) != 1) continue;
        final others =
            jobs.where((j) => j != cur).map((j) => (s: j.startT, e: j.endT, kind: j.kind, dir: j.dir)).toList();
        final cw = coverWindow(o, cur.kind);
        final cands = candidateSlots(o, cur.kind, cw.floor, cw.hi, window: window)
            .where((s) => s.station == cur.station && s.startT >= prevEnd)
            .toList()
          ..sort((a, b) => (a.startT - cur.startT).abs().compareTo((b.startT - cur.startT).abs()));
        // Dostępność rezerwowego (R18) obowiązuje także przy relokacji —
        // każda inna ścieżka (_pickReserve, optymalizator, naprawa,
        // rebalans) ją respektuje, więc bez tego sprawdzenia R20b mógł
        // przesunąć podmianę na slot kończący się PO zadeklarowanym availTo
        // (albo zaczynający przed availFrom), czyli dać przydział, którego
        // rezerwowy fizycznie nie zrobi.
        final avail = rs.where((x) => x.ref.id == cur.reserveId).firstOrNull?.ref;
        for (final ns in cands) {
          final nS = ns.startT;
          final nE = ns.endT;
          if (avail?.availFrom != null && nS < avail!.availFrom!) continue;
          if (avail?.availTo != null && nE > avail!.availTo!) continue;
          if (others.any((j) => _tooClose(cur.station, j.s, j.e, j.kind, j.dir, nS, nE, ns.kind, ns.dir))) continue;
          if (!(ns.dir == handoverDir || nS - prevEnd > xfer)) continue;
          if (next != null && next.station != BreakStation.a1 && next.station != BreakStation.a23) {
            final hd2 = returnsOppositeTrack(ns.kind) ? ns.dir.opposite : ns.dir;
            if (next.dir != hd2 && next.startT - nE <= xfer) continue;
          }
          final idx = assignments[cur.obiegId]!.indexOf(cur);
          assignments[cur.obiegId]![idx] = cur.copyWith(startT: nS, dir: ns.dir, durationMin: ns.durationMin);
          jobs[i] = assignments[cur.obiegId]![idx];
          break;
        }
      }
    }
  }

  // R20 — wykrycie "łapania pociągu z drugiej strony peronu": rezerwowy
  // oddaje pociąg (koniec poprzedniej podmiany) → musi przejść na drugi
  // peron → zdążyć na wsiadanie do następnej, w oknie ≤ bufor.
  final jobsByRes = <String, List<BreakAssignment>>{};
  for (final list in assignments.values) {
    for (final a in list) {
      if (a.reserveId != null) (jobsByRes[a.reserveId!] ??= []).add(a);
    }
  }
  for (final entry in jobsByRes.entries) {
    final jobs = [...entry.value]..sort((a, b) => a.startT.compareTo(b.startT));
    for (var i = 1; i < jobs.length; i++) {
      final prev = jobs[i - 1];
      final cur = jobs[i];
      // Krańcówki (A1, A23): oba kierunki odjeżdżają z krańca, pociąg i tak
      // tam zawraca — nie ma "przeskoku na drugi tor".
      if (cur.station == BreakStation.a1 || cur.station == BreakStation.a23) continue;
      final handoverDir = returnsOppositeTrack(prev.kind) ? prev.dir.opposite : prev.dir;
      final gap = cur.startT - prev.endT;
      if (cur.dir != handoverDir && gap <= xfer) {
        final idx = assignments[cur.obiegId]!.indexOf(cur);
        assignments[cur.obiegId]![idx] = cur.copyWith(crossTrack: true);
      }
    }
  }

  return ReliefPlan(assignments: assignments, unassigned: unassigned);
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
