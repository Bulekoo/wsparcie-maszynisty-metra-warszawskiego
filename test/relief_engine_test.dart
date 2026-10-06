import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/relief_break.dart';
import 'package:maszynista_metra/services/relief_engine.dart';
import 'package:maszynista_metra/services/relief_shift_window.dart';

/// Jeden pełny "lap" (tam i z powrotem, Kabaty↔Młociny) zdarzeń na stacjach
/// przerwowych, zaczynający się o [startAt] — 90 min łącznie (45 min w jedną
/// stronę), zgodnie z "cała ~90 min" z ZASADY.md. Pozycje pośrednich stacji
/// dobrane tak, żeby "połówka" (najbliższe minięcie w przeciwnym kierunku)
/// wypadała w okolicach 45 min, zgodnie z regułą.
List<StationEvent> _lapEvents(int startAt) {
  const half = 2700; // 45 min w jedną stronę
  const a7 = 810;
  const a11 = 1296;
  const a18 = 2106;
  return [
    StationEvent(t: startAt, station: BreakStation.a1, dir: ReliefDir.mlociny),
    StationEvent(t: startAt + a7, station: BreakStation.a7, dir: ReliefDir.mlociny),
    StationEvent(t: startAt + a11, station: BreakStation.a11, dir: ReliefDir.mlociny),
    StationEvent(t: startAt + a18, station: BreakStation.a18, dir: ReliefDir.mlociny),
    StationEvent(t: startAt + half, station: BreakStation.a23, dir: ReliefDir.mlociny),
    StationEvent(t: startAt + half + (half - a18), station: BreakStation.a18, dir: ReliefDir.kabaty),
    StationEvent(t: startAt + half + (half - a11), station: BreakStation.a11, dir: ReliefDir.kabaty),
    StationEvent(t: startAt + half + (half - a7), station: BreakStation.a7, dir: ReliefDir.kabaty),
    StationEvent(t: startAt + half + half, station: BreakStation.a1, dir: ReliefDir.kabaty),
  ];
}

const _lapSec = 5400; // 90 min

ReliefObieg _obieg(
  String id, {
  required int entryT,
  required int laps,
  double? loops,
  bool throughShift = false,
  ObiegType type = ObiegType.full,
}) {
  final events = <StationEvent>[];
  for (var i = 0; i < laps; i++) {
    events.addAll(_lapEvents(entryT + i * _lapSec));
  }
  return ReliefObieg(
    id: id,
    type: type,
    events: events,
    firstT: events.first.t,
    lastT: events.last.t,
    seqOrder: 0,
    loops: loops ?? laps.toDouble(),
    lapSec: _lapSec,
    throughShift: throughShift,
    shiftEntryT: entryT,
    cleaning: false,
  );
}

void main() {
  final window2 = BreakShiftWindow.shift2;
  // 14:30 -> 22:00 to 7,5h = 5 pełnych 90-minutowych kół.
  const entry2 = 14 * 3600 + 30 * 60;

  test(
      'ten sam rezerwowy nigdy nie zaczyna kolejnej przerwy w chwili (albo szybciej niż minimalny '
      'bufor po) zakończenia poprzedniej — fizycznie niewykonalne (regresja, zweryfikowana odtwarzalnie: '
      'bez poprawki ten dokładny scenariusz daje obu obiegom to samo r1, start B == koniec A co do sekundy)',
      () {
    // entryB dobrane tak (z uwzględnieniem zaokrąglenia durationMin do pełnej
    // minuty w Slot.endT — stąd 2820, nie "surowe" 2808), żeby połówka A11
    // obiegu B zaczynała się DOKŁADNIE w momencie zakończenia połówki A11
    // obiegu A (0 sekund odstępu, zweryfikowane wprost: 53496-56316 i
    // 56316-59136).
    final obiegA = _obieg('A', entryT: entry2, laps: 1);
    final obiegB = _obieg('B', entryT: entry2 + 2820, laps: 1);
    final reserves = [const Reserve(id: 'r1', name: 'Jedyny', station: BreakStation.a11)];
    final forced = {'A': BreakKind.polowka, 'B': BreakKind.polowka};
    final plan = planBreaks([obiegA, obiegB], reserves, opts: PlanOptions(window: window2, forcedKinds: forced));
    final jobs = plan.assignments.values.expand((l) => l).where((a) => a.reserveId == 'r1').toList()
      ..sort((a, b) => a.startT.compareTo(b.startT));
    for (var i = 1; i < jobs.length; i++) {
      expect(jobs[i].startT, greaterThanOrEqualTo(jobs[i - 1].endT + 60),
          reason: 'ten sam rezerwowy nie może zaczynać kolejnej przerwy w chwili końca poprzedniej');
    }
  });

  group('przejście na drugi peron (zmiana kierunku) wymaga 2–3 min, nie tylko 60 s', () {
    // entryB dobrane tak (analogicznie do testu 0-sekundowego wyżej), żeby
    // druga połówka (B) zaczynała się dokładnie 80 s po końcu pierwszej (A)
    // — obie na A11, obie "połówka" (zawsze kończy się ZMIANĄ kierunku, patrz
    // returnsOppositeTrack). 80 s spełnia stary, ogólny próg 60 s, ale NIE
    // spełnia nowego, twardszego progu dla przeskoku na drugi peron (180 s) —
    // zweryfikowane odtwarzalnie: bez tej poprawki (git stash na
    // relief_engine.dart) silnik faktycznie przydzielał tu obu B z gap=80.
    test('zbyt ciasny przeskok (80 s) NIE jest akceptowany — obieg zostaje bez przerwy zamiast złamać bufor', () {
      final obiegA = _obieg('A', entryT: entry2, laps: 1);
      final obiegB = _obieg('B', entryT: entry2 + 2900, laps: 1);
      final reserves = [const Reserve(id: 'r1', name: 'Jedyny', station: BreakStation.a11)];
      final forced = {'A': BreakKind.polowka, 'B': BreakKind.polowka};
      final plan = planBreaks([obiegA, obiegB], reserves, opts: PlanOptions(window: window2, forcedKinds: forced));
      final jobs = plan.assignments.values.expand((l) => l).where((a) => a.reserveId == 'r1').toList();
      expect(jobs.length, 1,
          reason: 'jedyny rezerwowy nie może wziąć obu — 80 s to za mało na przejście peronu, więc B zostaje BRAK');
      expect(plan.unassigned, contains('B'));
    });

    test('gdy przeskok ma dokładnie 180 s, jest już akceptowany', () {
      final obiegA = _obieg('A', entryT: entry2, laps: 1);
      final obiegB = _obieg('B', entryT: entry2 + 3000, laps: 1);
      final reserves = [const Reserve(id: 'r1', name: 'Jedyny', station: BreakStation.a11)];
      final forced = {'A': BreakKind.polowka, 'B': BreakKind.polowka};
      final plan = planBreaks([obiegA, obiegB], reserves, opts: PlanOptions(window: window2, forcedKinds: forced));
      final jobs = plan.assignments.values.expand((l) => l).where((a) => a.reserveId == 'r1').toList()
        ..sort((a, b) => a.startT.compareTo(b.startT));
      expect(jobs.length, 2);
      expect(jobs[1].startT - jobs[0].endT, greaterThanOrEqualTo(180));
    });

    test('krańcówka A1: zmiana kierunku NIE wymaga przeskoku (pociąg i tak tam zawraca)', () {
      // Ten sam gap (80 s), ale na A1 (krańcówka, 2 koła żeby "cała" miała
      // gdzie się domknąć) zamiast A11 — wystarcza zwykłe 60 s, tak jak przed
      // tą zmianą, mimo że kierunek zdarzenia startowego też się "zmienia".
      final obiegA = _obieg('A', entryT: entry2, laps: 2);
      final obiegB = _obieg('B', entryT: entry2 + 5480, laps: 2);
      final reserves = [const Reserve(id: 'r1', name: 'Jedyny', station: BreakStation.a1)];
      final forced = {'A': BreakKind.cala, 'B': BreakKind.cala};
      final plan = planBreaks([obiegA, obiegB], reserves, opts: PlanOptions(window: window2, forcedKinds: forced));
      final jobs = plan.assignments.values.expand((l) => l).where((a) => a.reserveId == 'r1').toList();
      expect(jobs.length, 2, reason: 'na krańcówce A1 nie ma przeskoku na drugi peron, sam 60 s bufor wystarcza');
    });
  });

  group('R9 — pokrycie: każdy obieg dostaje ≥1 przerwę', () {
    test('przy wystarczającej rezerwie żaden obieg nie zostaje bez przerwy', () {
      final obiegi = [
        _obieg('1', entryT: entry2, laps: 5),
        _obieg('2', entryT: entry2, laps: 5),
        _obieg('3', entryT: entry2, laps: 5),
      ];
      final reserves = [
        const Reserve(id: 'r1', name: 'A', station: BreakStation.a1),
        const Reserve(id: 'r2', name: 'B', station: BreakStation.a7),
        const Reserve(id: 'r3', name: 'C', station: BreakStation.a11),
        const Reserve(id: 'r4', name: 'D', station: BreakStation.a18),
        const Reserve(id: 'r5', name: 'E', station: BreakStation.a23),
      ];
      final plan = planBreaks(obiegi, reserves, opts: PlanOptions(window: window2));
      expect(plan.unassigned, isEmpty,
          reason: 'to jest dokładnie ten typ awarii zgłoszony jako powód przepisania silnika od nowa');
      for (final o in obiegi) {
        final assigned = (plan.assignments[o.id] ?? []).any((a) => a.reserveId != null);
        expect(assigned, isTrue, reason: 'obieg ${o.id} powinien mieć obsadzoną przerwę');
      }
    });

    test('przy skrajnym niedoborze silnik i tak nie zostawia BRAK, jeśli da się zejść na połówkę', () {
      // Więcej obiegów niż jeden rezerwowy mógłby unieść całymi przerwami —
      // silnik musi zejść na połówki (R6/R10), nie zostawić kogoś bez niczego.
      final obiegi = List.generate(4, (i) => _obieg('${i + 1}', entryT: entry2, laps: 5));
      final reserves = [const Reserve(id: 'r1', name: 'Jedyny', station: BreakStation.a11)];
      final plan = planBreaks(obiegi, reserves, opts: PlanOptions(window: window2));
      // A11 dopuszcza całą i połówkę — jeden rezerwowy (limit 3 "całe"
      // równoważne) powinien pokryć część, ale nie musi wszystkie 4; test
      // pilnuje tylko, że silnik NIE WYWALA SIĘ i nikogo nie pomija bez
      // próby (sygnał BRAK jest jawny, nie cichy).
      expect(plan.assignments.length + plan.unassigned.length, greaterThanOrEqualTo(obiegi.length));
    });
  });

  test('R13 — limit obciążenia rezerwowego (~3 całe równoważne) nie jest przekraczany', () {
    final obiegi = List.generate(6, (i) => _obieg('${i + 1}', entryT: entry2, laps: 5));
    final reserves = [const Reserve(id: 'r1', name: 'A', station: BreakStation.a1)];
    final plan = planBreaks(obiegi, reserves, opts: PlanOptions(window: window2));
    var loadEq = 0.0;
    for (final list in plan.assignments.values) {
      for (final a in list) {
        if (a.reserveId == 'r1') loadEq += a.kind.calaEq;
      }
    }
    expect(loadEq, lessThanOrEqualTo(kMaxReserveLoadEq + 1e-6));
  });

  test('maxJobs=1 na stacji oferującej połówkę (ułamkowe loadEq) nie jest przekraczane', () {
    // Rozstawione (nie identyczne) godziny wjazdu — żeby sloty połówek
    // poszczególnych obiegów nie pokrywały się w czasie.
    //
    // Uwaga: to test obronny dla `rebalanceStations`'s fillCandidates —
    // filtr tam patrzył wyłącznie na loadEq < targetEq, nie na count < cap,
    // więc teoretycznie mógł dołożyć drugą (ułamkową) przerwę rezerwowemu
    // ograniczonemu do jednej. Dopisana tu prosta poprawka (`relief_engine.dart`,
    // `rebalanceStations`) to zamyka. NIE udało mi się jednak w praktyce
    // skonstruować scenariusza, który bez tej poprawki faktycznie zawodzi —
    // kolejność wyboru "fill" (malejąco po loadEq) i to, że optymalizator już
    // respektuje count<cap na etapie pierwszego przydziału, zdają się w
    // praktyce chronić przed tym niezależnie. Zostawiam test jako pilnowanie
    // inwariantu na przyszłość, nie jako potwierdzony, odtwarzalny regres.
    final obiegi = List.generate(6, (i) => _obieg('${i + 1}', entryT: entry2 + i * 3600, laps: 5));
    final reserves = [
      const Reserve(id: 'r1', name: 'Ograniczony', station: BreakStation.a11, maxJobs: 1),
      const Reserve(id: 'r2', name: 'Zwykły A', station: BreakStation.a11),
    ];
    final forced = {for (final o in obiegi) o.id: BreakKind.polowka};
    final plan = planBreaks(obiegi, reserves, opts: PlanOptions(window: window2, forcedKinds: forced));
    final r1Jobs = plan.assignments.values.expand((l) => l).where((a) => a.reserveId == 'r1').length;
    expect(r1Jobs, lessThanOrEqualTo(1));
  });

  test('R17 — rezerwa ruchowa A1 (rolling) domyślnie ograniczona do 1 koła', () {
    final obiegi = List.generate(3, (i) => _obieg('${i + 1}', entryT: entry2, laps: 5));
    final reserves = [const Reserve(id: 'r1', name: 'Kopyt', station: BreakStation.a1, rolling: true)];
    final plan = planBreaks(obiegi, reserves, opts: PlanOptions(window: window2));
    final jobs = plan.assignments.values.expand((l) => l).where((a) => a.reserveId == 'r1').length;
    expect(jobs, lessThanOrEqualTo(1));
  });

  test('pin — rezerwowy z pinem robi wskazany obieg na swojej stacji', () {
    final obiegi = [
      _obieg('1', entryT: entry2, laps: 5),
      _obieg('2', entryT: entry2, laps: 5),
    ];
    final reserves = [
      const Reserve(id: 'r1', name: 'A', station: BreakStation.a7, pins: ['2']),
      const Reserve(id: 'r2', name: 'B', station: BreakStation.a7),
    ];
    final plan = planBreaks(obiegi, reserves, opts: PlanOptions(window: window2));
    final assignedTo2 = (plan.assignments['2'] ?? []).where((a) => a.reserveId == 'r1');
    expect(assignedTo2, isNotEmpty, reason: 'pin powinien wymusić r1 na obiegu 2');
  });

  test('blocked — zablokowany rezerwowy nigdy nie dostaje przydziału', () {
    final obiegi = List.generate(3, (i) => _obieg('${i + 1}', entryT: entry2, laps: 5));
    final reserves = [
      const Reserve(id: 'r1', name: 'Zablokowany', station: BreakStation.a1, blocked: true),
      const Reserve(id: 'r2', name: 'Wolny', station: BreakStation.a1),
    ];
    final plan = planBreaks(obiegi, reserves, opts: PlanOptions(window: window2));
    final usedBlocked = plan.assignments.values.expand((l) => l).any((a) => a.reserveId == 'r1');
    expect(usedBlocked, isFalse);
  });

  group('1. zmiana — strukturalne (bez potwierdzonego "poprawnego" wyniku jeszcze)', () {
    const entry1 = 6 * 3600;
    final window1 = BreakShiftWindow.shift1;

    test('planBreaks nie wywala się i każdy obieg jest albo assigned, albo w unassigned', () {
      // Okno 1. zmiany to tylko 6:00–13:00 (7h) — 3 pełne 90-min koła.
      final obiegi = [
        _obieg('1', entryT: entry1, laps: 3),
        _obieg('2', entryT: entry1, laps: 3),
      ];
      final reserves = [
        const Reserve(id: 'r1', name: 'A', station: BreakStation.a1),
        const Reserve(id: 'r2', name: 'B', station: BreakStation.a11),
      ];
      final plan = planBreaks(obiegi, reserves, opts: PlanOptions(window: window1));
      for (final o in obiegi) {
        final hasAssignment = plan.assignments.containsKey(o.id);
        final isUnassigned = plan.unassigned.contains(o.id);
        expect(hasAssignment || isUnassigned, isTrue);
      }
    });
  });

  group('F049 — R20b (relokacja ciasnego przeskoku) respektuje availFrom/availTo rezerwowego', () {
    test('przesunięta podmiana nie kończy się po availTo — zostaje ciasny slot (⚠) zamiast przydziału poza dostępnością',
        () {
      // A (1 koło) dostaje połówkę A11 Młociny 14:51–15:38; B (2 koła) ma
      // połówkę A11 Młociny dokładnie 180 s po końcu A — dopuszczalne
      // (twardy próg przeskoku 3 min), ale w buforze R20 (5 min), więc R20b
      // szuka B innego slotu A11: najbliższy to A11 Kabaty 16:28–17:11.
      // Rezerwowy pracuje tylko do 16:45 — pierwotny slot B (do 16:28)
      // mieści się, przesunięty już NIE. Bez poprawki silnik przesuwał B
      // na 16:28–17:11 mimo availTo, czego żadna inna ścieżka nie robi.
      final obiegA = _obieg('A', entryT: entry2, laps: 1);
      final obiegB = _obieg('B', entryT: entry2 + 3000, laps: 2);
      final availTo = entry2 + 8100; // 16:45
      final reserves = [Reserve(id: 'r1', name: 'Jedyny', station: BreakStation.a11, availTo: availTo)];
      final forced = {'A': BreakKind.polowka, 'B': BreakKind.polowka};
      final plan = planBreaks([obiegA, obiegB], reserves, opts: PlanOptions(window: window2, forcedKinds: forced));
      final jobs = plan.assignments.values.expand((l) => l).where((a) => a.reserveId == 'r1').toList()
        ..sort((a, b) => a.startT.compareTo(b.startT));
      expect(jobs.length, 2, reason: 'oba obiegi mieszczą się w dostępności rezerwowego (do 16:45)');
      for (final j in jobs) {
        expect(j.endT, lessThanOrEqualTo(availTo),
            reason: 'podmiana ${hhmm(j.startT)}–${hhmm(j.endT)} wychodzi poza availTo=${hhmm(availTo)}');
      }
    });

    test('bez ograniczenia dostępności R20b nadal rozluźnia ciasny przeskok (kontrola, że scenariusz jest realny)',
        () {
      final obiegA = _obieg('A', entryT: entry2, laps: 1);
      final obiegB = _obieg('B', entryT: entry2 + 3000, laps: 2);
      final reserves = [const Reserve(id: 'r1', name: 'Jedyny', station: BreakStation.a11)];
      final forced = {'A': BreakKind.polowka, 'B': BreakKind.polowka};
      final plan = planBreaks([obiegA, obiegB], reserves, opts: PlanOptions(window: window2, forcedKinds: forced));
      final jobs = plan.assignments.values.expand((l) => l).where((a) => a.reserveId == 'r1').toList()
        ..sort((a, b) => a.startT.compareTo(b.startT));
      expect(jobs.length, 2);
      expect(jobs[1].startT - jobs[0].endT, greaterThan(kXferBufferMin * 60),
          reason: 'R20b powinien przesunąć B na slot poza buforem przeskoku, gdy dostępność na to pozwala');
    });
  });

  group('F072 — koniec przerwy nie może wypaść po realnym przekazaniu zmiany (window.end)', () {
    test('1. zmiana: cała startująca przed 13:00, ale wracająca po 13:00, nie jest slotem', () {
      // Obieg wjeżdża 7:30 i kręci 5 kół (do 15:00). Cała na A1 z 12:00
      // (start ≤ 13:00, więc wg samych sufitów startu dopuszczalna) wraca na
      // A1 dopiero o 13:30 — już po przekazaniu 1→2 zmiana.
      final w = BreakShiftWindow.shift1;
      final o = _obieg('1', entryT: 7 * 3600 + 30 * 60, laps: 5);
      final slots = candidateSlots(o, BreakKind.cala, (_) => 0, w.latestFirst, window: w);
      expect(slots, isNotEmpty);
      for (final s in slots) {
        expect(s.endT, lessThanOrEqualTo(w.end), reason: 'slot ${hhmm(s.startT)}–${hhmm(s.endT)} kończy się po 13:00');
      }
      expect(slots.any((s) => s.station == BreakStation.a1 && s.startT == 12 * 3600), isFalse,
          reason: 'cała A1 12:00–13:30 wychodzi poza koniec zmiany');
      expect(slots.any((s) => s.station == BreakStation.a1 && s.startT == 10 * 3600 + 30 * 60), isTrue,
          reason: 'cała A1 10:30–12:00 mieści się i musi zostać');
    });

    test('2. zmiana: sloty mieszczące się przed 22:00 zostają bez zmian (regresja)', () {
      final w = BreakShiftWindow.shift2;
      final o = _obieg('1', entryT: entry2, laps: 5);
      final slots = candidateSlots(o, BreakKind.cala, (_) => 0, w.end, window: w);
      expect(slots.any((s) => s.station == BreakStation.a1 && s.startT == 19 * 3600), isTrue,
          reason: 'cała A1 19:00–20:30 kończy się przed 22:00');
      for (final s in slots) {
        expect(s.endT, lessThanOrEqualTo(w.end));
      }
    });
  });
}
