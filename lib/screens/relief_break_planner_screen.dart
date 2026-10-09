import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../data/repositories/schedule_repository.dart';
import '../data/repositories/shift_repository.dart';
import '../models/crew_roster.dart';
import '../models/day_type.dart';
import '../models/relief_break.dart';
import '../models/relief_roster.dart';
import '../models/train_order_swap.dart';
import '../services/crew_roster_sync_service.dart';
import '../services/relief_delay_estimate.dart';
import '../services/relief_engine.dart';
import '../services/relief_roster_reserve_adapter.dart';
import '../services/relief_roster_sync_service.dart';
import '../services/relief_schedule_adapter.dart';
import '../services/relief_shift_window.dart';
import '../services/train_order_swap_sync_service.dart';
import '../services/relief_stations.dart';
import 'duty_roster_screen.dart';

/// Numeryczna część numeru obiegu (np. "S25" → 25, "D14" → 14, "7" → 7) —
/// zgodna z numeracją drużyn na Płachcie (`arabicNumberForTeamId`), gdzie
/// pozycja n na liście drużyn ZAWSZE odpowiada temu numerowi, niezależnie od
/// litery prefiksu (drużyna "XXIII D23" ma numer 23, obieg w rozkładzie dla
/// tej samej drużyny bywa oznaczony "S23" — różne litery, ten sam numer).
int? _obiegArabicNumber(String obiegId) {
  final m = RegExp(r'\d+').firstMatch(obiegId);
  return m == null ? null : int.tryParse(m.group(0)!);
}

/// Maszynista drużyny odpowiadającej temu obiegowi na danej zmianie, wg
/// Płachty drużyn (nie manewrowej) — patrz [_obiegArabicNumber]. Pusty
/// string, gdy Płachta nie ma jeszcze wpisanego nazwiska dla tej zmiany.
String? _driverNameFromCrewRoster(CrewRoster? roster, String obiegId, int shift) {
  if (roster == null) return null;
  final n = _obiegArabicNumber(obiegId);
  if (n == null) return null;
  for (final team in roster.teams) {
    if (arabicNumberForTeamId(team.id) != n) continue;
    final assignment = shift == 1 ? team.shift1 : (shift == 2 ? team.shift2 : team.shift3);
    final name = assignment.machinistName.trim();
    return name.isEmpty ? null : name;
  }
  return null;
}

/// Podgląd "S36-Jeleń" na liście jeszcze niezgłoszonych szczytów, zanim
/// pisarz w ogóle dotknie "Zgłosił się" — żeby nie musiał pamiętać/zgadywać,
/// kto jedzie którym obiegiem. Sam numer, gdy Płachta drużyn nie ma jeszcze
/// wpisanego nazwiska dla tej zmiany.
String obiegLabelWithDriver(ReliefObieg o, CrewRoster? crewRoster, int shift) {
  final name = _driverNameFromCrewRoster(crewRoster, o.id, shift);
  return name == null ? o.id : '${o.id}-$name';
}

/// Nakłada ręczne zamiany kolejności z "Sytuacji ruchowej" — realna
/// kolejność, w jakiej pociągi jadą, bywa inna niż w rozkładzie (dyspozytor
/// każe jednemu wyprzedzić drugi, instruktor to odnotowuje na tamtym
/// ekranie); przenosi oś czasu (godziny/koła/wjazd) między dwoma obiegami,
/// zostawiając ich TOŻSAMOŚĆ (id/typ) bez zmian — bo to od tego id zależą
/// piny rezerwowych, dopasowanie do Płachty drużyn itd., zmienia się tylko
/// to, WEDŁUG JAKIEGO rozkładu dany obieg faktycznie jedzie. Kolejność
/// stosowania wg [TrainOrderSwap.swappedAtSeconds] dla deterministycznego
/// wyniku przy kilku zazębiających się zamianach.
List<ReliefObieg> applyOrderSwaps(List<ReliefObieg> obiegi, List<TrainOrderSwap> swaps) {
  if (swaps.isEmpty) return obiegi;
  final byId = {for (final o in obiegi) o.id: o};
  final ordered = [...swaps]..sort((a, b) => a.swappedAtSeconds.compareTo(b.swappedAtSeconds));
  for (final swap in ordered) {
    final a = byId[swap.obiegA];
    final b = byId[swap.obiegB];
    if (a == null || b == null) continue;
    byId[swap.obiegA] = ReliefObieg(
      id: a.id,
      type: a.type,
      events: b.events,
      firstT: b.firstT,
      lastT: b.lastT,
      seqOrder: a.seqOrder,
      loops: b.loops,
      lapSec: b.lapSec,
      throughShift: b.throughShift,
      shiftEntryT: b.shiftEntryT,
      cleaning: b.cleaning,
    );
    byId[swap.obiegB] = ReliefObieg(
      id: b.id,
      type: b.type,
      events: a.events,
      firstT: a.firstT,
      lastT: a.lastT,
      seqOrder: b.seqOrder,
      loops: a.loops,
      lapSec: a.lapSec,
      throughShift: a.throughShift,
      shiftEntryT: a.shiftEntryT,
      cleaning: a.cleaning,
    );
  }
  return obiegi.map((o) => byId[o.id]!).toList();
}

/// Generator przerw — natywny, dla 1. i 2. zmiany (M1). Zastępuje dawne
/// "Przerwy (beta)"/"Przerwy (beta 2)": ten sam sprawdzony silnik
/// ([planBreaks], patrz `relief_engine.dart`) i adapter rozkładu, ale
/// rezerwowi pochodzą automatycznie z żywej Płachty (nie ręcznego
/// wpisywania) i okno czasowe zależy od wybranej zmiany (patrz
/// [BreakShiftWindow]) zamiast być zaszyte pod 2. zmianę.
class ReliefBreakPlannerScreen extends StatefulWidget {
  const ReliefBreakPlannerScreen({super.key});

  @override
  State<ReliefBreakPlannerScreen> createState() => _ReliefBreakPlannerScreenState();
}

/// Przesuwa całą oś czasu obiegu o [deltaSec] — do zastosowania szacowanego/
/// wpisanego opóźnienia linii przed planowaniem. `shiftEntryT` (realny start
/// maszynisty) celowo NIE jest przesuwany — opóźnienie dotyczy RUCHU
/// pociągów, nie godziny, o której maszynista zaczął pracę (R3 liczy się
/// od grafiku, nie od bieżącego ruchu). Wydzielone z dawnej bety 2.
ReliefObieg _shiftObieg(ReliefObieg o, int deltaSec) {
  if (deltaSec == 0) return o;
  return ReliefObieg(
    id: o.id,
    type: o.type,
    events: o.events.map((e) => StationEvent(t: e.t + deltaSec, station: e.station, dir: e.dir)).toList(),
    firstT: o.firstT + deltaSec,
    lastT: o.lastT + deltaSec,
    seqOrder: o.seqOrder,
    loops: o.loops,
    lapSec: o.lapSec,
    throughShift: o.throughShift,
    shiftEntryT: o.shiftEntryT,
    cleaning: o.cleaning,
  );
}

class _ReliefBreakPlannerScreenState extends State<ReliefBreakPlannerScreen> {
  static const _lineName = 'M1';
  final _scheduleRepo = ScheduleRepository();
  final _adapter = ReliefScheduleAdapter();
  final _rosterSync = ReliefRosterSyncService();
  final _crewRosterSync = CrewRosterSyncService();
  final _swapSync = TrainOrderSwapSyncService();
  final _shiftRepo = ShiftRepository();

  int? _lineId;
  // Doba rozkładowa, nie kalendarzowa: o 00:30 generator ma pokazywać
  // jeszcze wczorajszą płachtę i czytać zamiany kolejności zapisane pod
  // wczorajszym kluczem (Sytuacja ruchowa zapisuje je przez
  // DepartureConfirmationRepository.todayKey() = serviceDay). Z gołym
  // DateTime.now() planer otwierał się po północy na jutrzejszym dniu.
  DateTime _date = serviceDay(DateTime.now());
  int _shift = 2;
  List<ReliefObieg> _obiegi = [];
  List<Reserve> _baseReserves = [];
  List<String> _rosterWarnings = [];
  final Map<String, Reserve> _overrides = {};
  List<Reserve> _freedPeakDrivers = [];
  CrewRoster? _crewRoster;
  int _orderSwapsApplied = 0;
  ReliefPlan _plan = ReliefPlan.empty;
  bool _loading = true;
  String? _loadError;
  bool _hasManualEdits = false;
  int _delayMin = 0;
  int? _suggestedDelayMin;

  BreakShiftWindow get _window => BreakShiftWindow.forShift(_shift);
  DayType get _dayType => DayTypeCode.fromDate(_date);

  List<Reserve> get _reserves => [
        ..._baseReserves.map((r) => _overrides[r.id] ?? r),
        ..._freedPeakDrivers,
      ];

  List<ReliefObieg> get _delayedObiegi =>
      _delayMin == 0 ? _obiegi : _obiegi.map((o) => _shiftObieg(o, _delayMin * 60)).toList();

  @override
  void initState() {
    super.initState();
    _init();
  }

  // Każdy odczyt w _init/_loadAll idzie przez try/catch: bez tego wyjątek
  // (np. permission-denied z Firestore dla konta bez pełnych uprawnień)
  // urywał ładowanie, zanim `_loading` wróciło na false — wieczny spinner
  // bez żadnej informacji. Zamiast tego ekran pokazuje komunikat i
  // "Spróbuj ponownie".
  Future<void> _init() async {
    try {
      final lines = await _scheduleRepo.getLines();
      _lineId = lines.where((l) => l.name == _lineName).map((l) => l.id).firstOrNull;
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = 'Nie udało się wczytać linii: $e';
        _loading = false;
      });
      return;
    }
    if (_lineId != null) await _loadAll();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _retryLoad() {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    return _lineId == null ? _init() : _loadAll();
  }

  Future<void> _loadAll() async {
    final lineId = _lineId;
    if (lineId == null) return;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    final dateKey = DateFormat('yyyy-MM-dd').format(_date);
    final List<ReliefObieg> rawObiegi;
    final ReliefRoster? roster;
    final CrewRoster? crewRoster;
    final List<TrainOrderSwap> swaps;
    final int? suggestedDelay;
    try {
      // Future.wait zamiast kolejnych await: gdy pierwszy odczyt padnie,
      // błędy pozostałych (już uruchomionych) nie zostają "bez właściciela"
      // jako unhandled async error.
      final results = await Future.wait<Object?>([
        _adapter.buildObiegi(lineId: lineId, dayType: _dayType.code, window: _window),
        _rosterSync.get(line: _lineName, date: dateKey),
        _crewRosterSync.get(line: _lineName, date: dateKey),
        // Jednorazowy odczyt (nie subskrypcja) — spójnie z resztą ekranu:
        // odświeża się przy przeładowaniu (zmiana/data), nie na żywo w tle.
        _swapSync.watchToday(line: _lineName, confirmationDate: dateKey).first,
        estimateLineDelayMinutes(_shiftRepo, lineName: _lineName),
      ]);
      rawObiegi = results[0] as List<ReliefObieg>;
      roster = results[1] as ReliefRoster?;
      crewRoster = results[2] as CrewRoster?;
      swaps = results[3] as List<TrainOrderSwap>;
      suggestedDelay = results[4] as int?;
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = 'Nie udało się wczytać danych generatora: $e';
        _loading = false;
      });
      return;
    }
    final obiegi = applyOrderSwaps(rawObiegi, swaps);
    final rosterResult = roster == null ? RosterReserveResult.empty : reservesFromRoster(roster, shift: _shift);
    if (!mounted) return;
    setState(() {
      _obiegi = obiegi..sort((a, b) => a.firstT.compareTo(b.firstT));
      _orderSwapsApplied = swaps.length;
      _baseReserves = rosterResult.reserves;
      _rosterWarnings = rosterResult.warnings;
      _overrides.clear();
      _freedPeakDrivers = [];
      _crewRoster = crewRoster;
      _plan = ReliefPlan.empty;
      _hasManualEdits = false;
      _suggestedDelayMin = suggestedDelay;
      _delayMin = suggestedDelay ?? 0;
      _loading = false;
    });
  }

  void _generatePlan() {
    try {
      final plan = planBreaks(_delayedObiegi, _reserves, opts: PlanOptions(window: _window));
      setState(() {
        _plan = plan;
        _hasManualEdits = false;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Nie udało się wygenerować planu: $e')),
      );
    }
  }

  /// Skrót obok "Generuj" — ten sam dwu-dotknięciowy przepływ co sekcja
  /// "Wolni maszyniści ze szczytów" w arkuszu Rezerwowi, ale bez otwierania
  /// arkusza: który obieg się zgłosił → na którą stację → gotowe.
  Future<void> _reportPeakDriver() async {
    final eligible = eligibleFinishedPeaks(_obiegi, _window, _freedPeakDrivers);
    if (eligible.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Brak zakończonych szczytów do zgłoszenia')),
      );
      return;
    }
    final obieg = await showDialog<ReliefObieg>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Który szczyt się zgłosił?'),
        children: eligible
            .map((o) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, o),
                  child: Text(
                    '${obiegLabelWithDriver(o, _crewRoster, _shift)} — koniec wg rozkładu ${hhmm(peakEndInWindow(o, _window))}',
                  ),
                ))
            .toList(),
      ),
    );
    if (obieg == null || !mounted) return;
    final station = await _pickStationDialog(context);
    if (station == null) return;
    final reserve = buildFreedPeakDriverReserve(obieg, station, _crewRoster, _shift);
    setState(() {
      _freedPeakDrivers = [..._freedPeakDrivers, reserve];
      _applyFreedDriverAssignment(reserve);
    });
  }

  /// Szuka JEDNEGO pasującego BRAK obiegu na stacji [reserve] i zwraca dla
  /// niego gotową przerwę — bez ruszania czegokolwiek innego w istniejącym
  /// planie (żadnego przeliczania [planBreaks] od nowa), żeby zgłoszenie
  /// wolnego maszynisty ze szczytu nigdy nie nadpisało już potwierdzonych
  /// albo trwających przerw innych obiegów. `null`, gdy nic pasującego nie
  /// ma (np. wszystko już obsadzone) — rezerwowy i tak trafia do puli, do
  /// ręcznego wykorzystania.
  BreakAssignment? _findSlotForFreedDriver(Reserve reserve) {
    final unassignedIds = _plan.unassigned.toSet();
    if (unassignedIds.isEmpty) return null;
    final window = _window;
    final floor = reserve.availFrom ?? 0;
    for (final o in _delayedObiegi.where((o) => unassignedIds.contains(o.id))) {
      for (final kind in kBreakDowngradeOrder) {
        final slots = candidateSlots(o, kind, (_) => floor, window.end, window: window)
            .where((s) => s.station == reserve.station && s.startT >= floor)
            .toList()
          ..sort((a, b) => a.startT.compareTo(b.startT));
        if (slots.isEmpty) continue;
        final slot = slots.first;
        return BreakAssignment(
          obiegId: o.id,
          station: slot.station,
          dir: slot.dir,
          startT: slot.startT,
          kind: slot.kind,
          durationMin: slot.durationMin,
          reserveId: reserve.id,
          manual: true,
        );
      }
    }
    return null;
  }

  /// Wpina przydział z [_findSlotForFreedDriver] wprost do [_plan] (dopisuje
  /// przerwę temu jednemu obiegowi, zdejmuje go z `unassigned`) — musi być
  /// wołane wewnątrz `setState`.
  void _applyFreedDriverAssignment(Reserve reserve) {
    final assignment = _findSlotForFreedDriver(reserve);
    if (assignment == null) return;
    _plan = _plan.withAssignment(assignment);
  }

  /// Cofa TYLKO przydział należący do [reserveId] (np. gdy pisarz odznaczy
  /// pomyłkowo zgłoszonego wolnego maszynistę) — nigdy niczyj inny, więc nie
  /// rusza już potwierdzonych/trwających przerw pozostałych obiegów.
  void _revertReserveAssignment(String reserveId) {
    _plan = _plan.withoutReserve(reserveId);
  }

  Future<void> _confirmGenerate() async {
    if (_reserves.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Brak rezerwowych na tej zmianie w Płachcie — uzupełnij ją najpierw')),
      );
      return;
    }
    if (_obiegi.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Brak obiegów dla wybranego dnia')),
      );
      return;
    }
    if (_hasManualEdits || _plan.assignments.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Wygenerować plan od nowa?'),
          content: const Text('Dotychczasowy plan (w tym ręczne poprawki) zostanie nadpisany.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Anuluj')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Generuj')),
          ],
        ),
      );
      if (ok != true) return;
    }
    _generatePlan();
  }

  int get _assignedCount => _obiegi.where((o) => (_plan.assignments[o.id] ?? []).any((a) => a.reserveId != null)).length;

  /// Plan pogrupowany per rezerwowy zamiast per obieg — jedna karta na
  /// osobę, jej przerwy posortowane chronologicznie; karty pogrupowane wg
  /// stacji (rezerwowy podmienia tylko na swojej, R14 — jedna stacja na
  /// osobę), a w obrębie stacji posortowane po starcie NAJWCZEŚNIEJSZEJ
  /// przerwy danej osoby (na życzenie).
  List<_ReserveSummary> get _reserveSummaries {
    final byReserve = <String, List<_ReserveJob>>{};
    for (final entry in _plan.assignments.entries) {
      for (final a in entry.value) {
        if (a.reserveId == null) continue;
        (byReserve[a.reserveId!] ??= [])
            .add(_ReserveJob(obiegId: entry.key, startT: a.startT, endT: a.endT, station: a.station, dir: a.dir));
      }
    }
    final result = byReserve.entries.map((e) {
      final jobs = [...e.value]..sort((a, b) => a.startT.compareTo(b.startT));
      final reserve = _reserves.where((r) => r.id == e.key).firstOrNull;
      return _ReserveSummary(name: reserve?.name ?? '?', station: reserve?.station ?? jobs.first.station, jobs: jobs);
    }).toList()
      ..sort((a, b) {
        final byStation = a.station.index.compareTo(b.station.index);
        if (byStation != 0) return byStation;
        return a.jobs.first.startT.compareTo(b.jobs.first.startT);
      });
    return result;
  }

  /// Spłaszczona wersja [_reserveSummaries] do renderowania w `SliverList`:
  /// nagłówek stacji (`BreakStation`) przed każdą grupą, potem jej karty.
  List<Object> get _reserveSummaryRows {
    final rows = <Object>[];
    BreakStation? lastStation;
    for (final summary in _reserveSummaries) {
      if (summary.station != lastStation) {
        rows.add(summary.station);
        lastStation = summary.station;
      }
      rows.add(summary);
    }
    return rows;
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime.now().subtract(const Duration(days: 3)),
      lastDate: DateTime.now().add(const Duration(days: 60)),
    );
    if (picked == null) return;
    setState(() => _date = picked);
    await _loadAll();
  }

  Future<void> _setShift(int shift) async {
    if (shift == _shift) return;
    setState(() => _shift = shift);
    await _loadAll();
  }

  Future<void> _manageReserves() async {
    final result = await showModalBottomSheet<_ReservesSheetResult>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _ReservesSheet(
        baseReserves: _baseReserves,
        overrides: _overrides,
        obiegi: _obiegi,
        warnings: _rosterWarnings,
        shift: _shift,
        window: _window,
        crewRoster: _crewRoster,
        freedPeakDrivers: _freedPeakDrivers,
        onOpenPlachty: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DutyRosterScreen())),
      ),
    );
    if (result == null) return;
    final oldFreedIds = _freedPeakDrivers.map((r) => r.id).toSet();
    final newFreedIds = result.freedPeakDrivers.map((r) => r.id).toSet();
    setState(() {
      _overrides
        ..clear()
        ..addAll(result.overrides);
      _freedPeakDrivers = result.freedPeakDrivers;
      // Usunięty w arkuszu (np. pomyłkowe zgłoszenie) — cofa TYLKO jego
      // własną przerwę, jeśli już ją dostał; nowo zgłoszony — dostaje od
      // razu przerwę do zrobienia (patrz _reportPeakDriver, ten sam
      // mechanizm, bo tu też pisarz mógł zgłosić kogoś przez sekcję
      // "Wolni maszyniści ze szczytów" zamiast skrótu przy Generuj).
      for (final id in oldFreedIds.difference(newFreedIds)) {
        _revertReserveAssignment(id);
      }
      for (final r in _freedPeakDrivers) {
        if (!oldFreedIds.contains(r.id)) _applyFreedDriverAssignment(r);
      }
    });
  }

  Future<void> _editAssignment(ReliefObieg obieg) async {
    final current = _plan.assignments[obieg.id] ?? const <BreakAssignment>[];
    final result = await showModalBottomSheet<_AssignmentEdit>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _AssignmentEditSheet(
        obieg: obieg,
        reserves: _reserves,
        current: current,
        window: _window,
      ),
    );
    if (result == null) return;
    // Zapis/usunięcie dotyka WYŁĄCZNIE wybranego w arkuszu wpisu — obieg z
    // dwiema przerwami (R16, kafelek "+1") nie traci drugiej przy zmianie
    // rezerwowego pierwszej.
    setState(() {
      if (result.clear) {
        _plan = _plan.withObiegAssignmentRemoved(obieg.id, result.index);
      } else if (result.slot != null && result.reserveId != null) {
        _plan = _plan.withObiegAssignmentReplaced(
          obieg.id,
          result.index,
          BreakAssignment(
            obiegId: obieg.id,
            station: result.slot!.station,
            dir: result.slot!.dir,
            startT: result.slot!.startT,
            kind: result.slot!.kind,
            durationMin: result.slot!.durationMin,
            reserveId: result.reserveId,
            manual: true,
          ),
        );
      }
      _hasManualEdits = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final dateLabel = DateFormat('dd.MM.yyyy').format(_date);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Generator przerw · M1'),
        actions: [
          TextButton.icon(
            onPressed: _loading ? null : _pickDate,
            icon: const Icon(Icons.calendar_today, size: 16),
            label: Text(dateLabel, style: const TextStyle(color: Colors.white)),
          ),
          IconButton(
            icon: const Icon(Icons.people),
            tooltip: 'Rezerwowi',
            onPressed: _loading ? null : _manageReserves,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _loadError != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_loadError!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: _retryLoad,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Spróbuj ponownie'),
                        ),
                      ],
                    ),
                  ),
                )
              : Column(
              children: [
                _buildHeader(),
                const Divider(height: 1),
                Expanded(
                  child: _obiegi.isEmpty
                      ? const Center(child: Text('Brak obiegów dla wybranego dnia'))
                      : CustomScrollView(
                          slivers: [
                            SliverPadding(
                              padding: const EdgeInsets.all(6),
                              sliver: SliverGrid(
                                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                                  maxCrossAxisExtent: 108,
                                  mainAxisSpacing: 4,
                                  crossAxisSpacing: 4,
                                  childAspectRatio: 0.85,
                                ),
                                delegate: SliverChildBuilderDelegate(
                                  (context, index) => _ObiegTile(
                                    obieg: _obiegi[index],
                                    assignments: _plan.assignments[_obiegi[index].id] ?? const [],
                                    reserves: _reserves,
                                    onTap: () => _editAssignment(_obiegi[index]),
                                  ),
                                  childCount: _obiegi.length,
                                ),
                              ),
                            ),
                            if (_reserveSummaries.isNotEmpty) ...[
                              const SliverToBoxAdapter(
                                child: Padding(
                                  padding: EdgeInsets.fromLTRB(12, 4, 12, 4),
                                  child: Text('Podział na maszynistów', style: TextStyle(fontWeight: FontWeight.bold)),
                                ),
                              ),
                              SliverList(
                                delegate: SliverChildBuilderDelegate(
                                  (context, index) {
                                    final item = _reserveSummaryRows[index];
                                    if (item is BreakStation) {
                                      return Padding(
                                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
                                        child: Text(
                                          '${item.code} ${kStations[item]!.name}',
                                          style: TextStyle(fontWeight: FontWeight.bold, color: Colors.grey.shade600),
                                        ),
                                      );
                                    }
                                    return _ReserveSummaryCard(summary: item as _ReserveSummary);
                                  },
                                  childCount: _reserveSummaryRows.length,
                                ),
                              ),
                              const SliverToBoxAdapter(child: SizedBox(height: 80)),
                            ],
                          ],
                        ),
                ),
              ],
            ),
      floatingActionButton: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_shift == 1) ...[
            FloatingActionButton.extended(
              heroTag: 'reportPeak',
              onPressed: _loading ? null : _reportPeakDriver,
              icon: const Icon(Icons.directions_walk),
              label: const Text('Zgłoś szczytowca'),
            ),
            const SizedBox(width: 12),
          ],
          FloatingActionButton.extended(
            heroTag: 'generate',
            onPressed: _loading ? null : _confirmGenerate,
            icon: const Icon(Icons.auto_awesome),
            label: const Text('Generuj'),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 1, label: Text('1. zmiana 6–14')),
                  ButtonSegment(value: 2, label: Text('2. zmiana 14–22')),
                ],
                selected: {_shift},
                onSelectionChanged: (s) => _setShift(s.first),
              ),
              const Spacer(),
              const Text('Opóźnienie linii', style: TextStyle(fontSize: 12, color: Colors.grey)),
              IconButton(
                icon: const Icon(Icons.remove_circle_outline),
                onPressed: () => setState(() => _delayMin -= 1),
              ),
              SizedBox(
                width: 36,
                child: Text('$_delayMin′', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              IconButton(
                icon: const Icon(Icons.add_circle_outline),
                onPressed: () => setState(() => _delayMin += 1),
              ),
            ],
          ),
          if (_suggestedDelayMin == null)
            const Text(
              'Brak podpowiedzi opóźnienia z aktywnych służb — wpisz ręcznie',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            )
          else if (_suggestedDelayMin != _delayMin)
            Text(
              'Podpowiedź z aktywnych służb: $_suggestedDelayMin′',
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
          if (_rosterWarnings.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(_rosterWarnings.join(' '), style: const TextStyle(fontSize: 11, color: Colors.orange)),
            ),
          if (_orderSwapsApplied > 0)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '$_orderSwapsApplied zamian(y) kolejności z Sytuacji ruchowej uwzględnione',
                style: const TextStyle(fontSize: 11, color: Colors.blueGrey),
              ),
            ),
          const SizedBox(height: 4),
          Row(
            children: [
              Text('${_dayType.label} · ${_obiegi.length} obiegów', style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(width: 12),
              Text('$_assignedCount obsadzonych', style: const TextStyle(color: Colors.green)),
              const SizedBox(width: 12),
              if (_plan.unassigned.isNotEmpty)
                Text('${_plan.unassigned.length} BRAK', style: const TextStyle(color: Colors.red)),
              const Spacer(),
              Text('${_reserves.length} rezerwowych', style: const TextStyle(color: Colors.grey, fontSize: 12)),
            ],
          ),
        ],
      ),
    );
  }
}

extension _FirstOrNullList<T> on List<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

extension _FirstOrNullIterable<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

/// Jeden mały prostokąt siatki obiegów — pokazuje od razu stację/godzinę/
/// rodzaj przerwy I kto ją robi, bez wchodzenia w środek; pełny edytor
/// ([_AssignmentEditSheet], z wyborem slotu/rezerwowego) jest nadal za
/// dotknięciem, dla zmiany albo drugiej/kolejnej przerwy tego obiegu.
class _ObiegTile extends StatelessWidget {
  final ReliefObieg obieg;
  final List<BreakAssignment> assignments;
  final List<Reserve> reserves;
  final VoidCallback onTap;

  const _ObiegTile({
    required this.obieg,
    required this.assignments,
    required this.reserves,
    required this.onTap,
  });

  String _reserveName(String? id) {
    if (id == null) return '';
    final r = reserves.where((r) => r.id == id).firstOrNull;
    return r?.name ?? '?';
  }

  @override
  Widget build(BuildContext context) {
    final hasBrak = assignments.any((a) => a.reserveId == null);
    final hasManual = assignments.any((a) => a.manual);
    final hasCrossTrack = assignments.any((a) => a.crossTrack);

    final Color bg;
    final Color fg;
    if (assignments.isEmpty) {
      bg = Theme.of(context).colorScheme.surfaceContainerHighest;
      fg = Theme.of(context).colorScheme.onSurfaceVariant;
    } else if (hasBrak) {
      bg = Colors.red.withValues(alpha: 0.18);
      fg = Colors.red.shade800;
    } else {
      bg = Colors.green.withValues(alpha: 0.18);
      fg = Colors.green.shade800;
    }

    final first = assignments.firstOrNull;
    final extra = assignments.length > 1 ? ' +${assignments.length - 1}' : '';

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          decoration: hasManual
              ? BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: fg, width: 1.5))
              : null,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
          child: Stack(
            children: [
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Text(
                    obieg.id,
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: fg),
                  ),
                  if (first == null)
                    Text(
                      obieg.loops.isFinite ? '🔁${obieg.loops.toStringAsFixed(1)}' : '🔁∞',
                      style: TextStyle(fontSize: 9, color: fg),
                    )
                  else ...[
                    Text(
                      '${first.station.code} ${hhmm(first.startT)}$extra',
                      style: TextStyle(fontSize: 9, color: fg),
                      textAlign: TextAlign.center,
                    ),
                    Text(
                      first.kind.label,
                      style: TextStyle(fontSize: 9, color: fg),
                    ),
                    Text(
                      first.reserveId == null ? 'BRAK' : _reserveName(first.reserveId),
                      style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: fg),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
              if (hasCrossTrack)
                const Positioned(top: 0, right: 0, child: Text('⚠', style: TextStyle(fontSize: 9))),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReserveJob {
  final String obiegId;
  final int startT;
  final int endT;
  final BreakStation station;
  final ReliefDir dir;
  const _ReserveJob({
    required this.obiegId,
    required this.startT,
    required this.endT,
    required this.station,
    required this.dir,
  });
}

/// Plan jednego rezerwowego — jego przerwy, już posortowane chronologicznie
/// (patrz `_reserveSummaries`); [station] to jego macierzysta stacja
/// podmienna (R14 — jedna na osobę), używana do grupowania kart.
class _ReserveSummary {
  final String name;
  final BreakStation station;
  final List<_ReserveJob> jobs;
  const _ReserveSummary({required this.name, required this.station, required this.jobs});
}

/// Karta jednego rezerwowego w sekcji "Podział na maszynistów" — imię,
/// potem każdy obieg z godziną startu, zakończenia i kierunkiem (do Kabat /
/// do Młocin) jego przerwy.
class _ReserveSummaryCard extends StatelessWidget {
  final _ReserveSummary summary;
  const _ReserveSummaryCard({required this.summary});

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(summary.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
            const SizedBox(height: 3),
            Text(
              summary.jobs
                  .map((j) => '${j.obiegId} (${hhmm(j.startT)}–${hhmm(j.endT)}, → ${j.dir.label})')
                  .join(', '),
              style: const TextStyle(fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

/// Zwracane przez [_ReservesSheet] po "Gotowe": ręczne nadpisania per
/// rezerwowy z Płachty + zaktualizowana lista wolnych maszynistów ze
/// szczytów (patrz [_ReservesSheetState._freed]).
class _ReservesSheetResult {
  final Map<String, Reserve> overrides;
  final List<Reserve> freedPeakDrivers;
  const _ReservesSheetResult({required this.overrides, required this.freedPeakDrivers});
}

/// Wybór jednej z 5 stacji przerwowych M1 — jedyny krok potrzebny do
/// zgłoszenia wolnego maszynisty ze szczytu (patrz `_markFreed`/
/// `_repickStation`); [current] zaznacza dotychczasowy wybór ptaszkiem, gdy
/// to zmiana stacji, nie pierwsze zgłoszenie.
/// Koniec TEJ tury (np. porannej, nie wieczornej — patrz [lastEventAtOrBefore])
/// w obrębie wybranej zmiany — NIE `obieg.lastT` (bezwzględny koniec całego
/// dnia), które dla obiegów jeżdżących dwiema turami (rano+wieczór, typowe
/// dla szczytów) pokazywałoby wieczorny zjazd nawet na 1. zmianie.
int peakEndInWindow(ReliefObieg o, BreakShiftWindow window) => lastEventAtOrBefore(o.events, window.end) ?? o.lastT;

/// Obiegi szczytowe, których tura w obrębie [window] się skończyła (można
/// zgłosić maszynistę jako wolnego) i które nie są już zgłoszone —
/// posortowane od najwcześniej skończonej. Współdzielone między szybkim
/// przyciskiem "Zgłoś szczytowca" a sekcją w arkuszu "Rezerwowi".
List<ReliefObieg> eligibleFinishedPeaks(List<ReliefObieg> obiegi, BreakShiftWindow window, List<Reserve> freed) {
  final list = obiegi
      .where((o) =>
          o.type == ObiegType.s && !o.throughShift && o.loops.isFinite && !freed.any((f) => f.id == 'freed:${o.id}'))
      .toList()
    ..sort((a, b) => peakEndInWindow(a, window).compareTo(peakEndInWindow(b, window)));
  return list;
}

/// Buduje wpis rezerwowego dla zgłoszonego wolnego maszynisty ze szczytu —
/// imię z Płachty drużyn (patrz [_driverNameFromCrewRoster]), zawsze
/// dokładnie jedna przerwa, "wolny od" = teraz (moment zgłoszenia).
Reserve buildFreedPeakDriverReserve(ReliefObieg obieg, BreakStation station, CrewRoster? crewRoster, int shift) {
  final name = _driverNameFromCrewRoster(crewRoster, obieg.id, shift) ?? 'Maszynista ${obieg.id}';
  final now = TimeOfDay.now();
  return Reserve(
    id: 'freed:${obieg.id}',
    name: name,
    station: station,
    maxJobs: 1,
    availFrom: now.hour * 3600 + now.minute * 60,
  );
}

Future<BreakStation?> _pickStationDialog(BuildContext context, {BreakStation? current}) {
  return showDialog<BreakStation>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('Na którą stację?'),
      children: BreakStation.values
          .map((s) => SimpleDialogOption(
                onPressed: () => Navigator.pop(context, s),
                child: Row(
                  children: [
                    Icon(s == current ? Icons.check : null, size: 18),
                    const SizedBox(width: 8),
                    Text('${s.code} ${kStations[s]!.name}'),
                  ],
                ),
              ))
          .toList(),
    ),
  );
}

class _ReservesSheet extends StatefulWidget {
  final List<Reserve> baseReserves;
  final Map<String, Reserve> overrides;
  final List<ReliefObieg> obiegi;
  final List<String> warnings;
  final int shift;
  final BreakShiftWindow window;
  final CrewRoster? crewRoster;
  final List<Reserve> freedPeakDrivers;
  final VoidCallback onOpenPlachty;

  const _ReservesSheet({
    required this.baseReserves,
    required this.overrides,
    required this.obiegi,
    required this.warnings,
    required this.shift,
    required this.window,
    required this.crewRoster,
    required this.freedPeakDrivers,
    required this.onOpenPlachty,
  });

  @override
  State<_ReservesSheet> createState() => _ReservesSheetState();
}

class _ReservesSheetState extends State<_ReservesSheet> {
  late Map<String, Reserve> _overrides;
  late List<Reserve> _freed;

  @override
  void initState() {
    super.initState();
    _overrides = Map.of(widget.overrides);
    _freed = List.of(widget.freedPeakDrivers);
  }

  Reserve _effective(Reserve base) => _overrides[base.id] ?? base;

  String _summary(Reserve r) {
    final parts = <String>[
      kStations[r.station]!.name,
      if (r.blocked) 'zablokowany',
      if (r.rolling) 'rezerwa ruchowa',
      if (r.manualOnly) 'tylko piny',
      if (r.maxJobs != null) 'limit ${r.maxJobs}',
      if (r.pins.isNotEmpty) 'piny: ${r.pins.join(", ")}',
      if (r.availFrom != null || r.availTo != null)
        'dostępność ${r.availFrom != null ? hhmm(r.availFrom!) : "?"}–${r.availTo != null ? hhmm(r.availTo!) : "?"}',
    ];
    return parts.join(' · ');
  }

  Future<void> _edit(Reserve base) async {
    final result = await showModalBottomSheet<Reserve>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _ReserveOverrideSheet(reserve: _effective(base), obiegi: widget.obiegi),
    );
    if (result == null) return;
    setState(() => _overrides[base.id] = result);
  }

  List<ReliefObieg> get _eligibleFinishedPeaks => eligibleFinishedPeaks(widget.obiegi, widget.window, _freed);

  /// Dokładnie dwa dotknięcia, nic więcej: dotknięcie obiegu = zgłoszenie
  /// gotowości (maszynista właśnie wrócił i się zgłosił — patrz opis niżej),
  /// wybór stacji na liście = gotowe.
  Future<void> _markFreed(ReliefObieg obieg) async {
    final station = await _pickStationDialog(context);
    if (station == null) return;
    setState(() => _freed.add(buildFreedPeakDriverReserve(obieg, station, widget.crewRoster, widget.shift)));
  }

  Future<void> _repickStation(Reserve existing) async {
    final station = await _pickStationDialog(context, current: existing.station);
    if (station == null) return;
    setState(() {
      final idx = _freed.indexWhere((f) => f.id == existing.id);
      if (idx != -1) {
        _freed[idx] = Reserve(
          id: existing.id,
          name: existing.name,
          station: station,
          maxJobs: 1,
          availFrom: existing.availFrom,
        );
      }
    });
  }

  Widget _freedSection() {
    final eligible = _eligibleFinishedPeaks;
    if (_freed.isEmpty && eligible.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text('Wolni maszyniści ze szczytów', style: TextStyle(fontWeight: FontWeight.bold)),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 2, 16, 4),
          child: Text(
            'Dotknij dopiero, gdy maszynista faktycznie wróci i się zgłosi jako wolny — '
            'zjazd wg rozkładu to tylko orientacyjna podpowiedź kolejności, nie dowód, że już skończył.',
            style: TextStyle(fontSize: 11, color: Colors.grey),
          ),
        ),
        for (final r in _freed)
          ListTile(
            dense: true,
            leading: CircleAvatar(child: Text(r.station.code.substring(1))),
            title: Text(r.name),
            subtitle: Text('${kStations[r.station]!.name} · wolny od ${hhmm(r.availFrom ?? 0)}'),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline),
              onPressed: () => setState(() => _freed.removeWhere((f) => f.id == r.id)),
            ),
            onTap: () => _repickStation(r),
          ),
        for (final o in eligible)
          ListTile(
            dense: true,
            leading: const Icon(Icons.directions_walk),
            title: Text(obiegLabelWithDriver(o, widget.crewRoster, widget.shift)),
            subtitle: Text('koniec szczytu wg rozkładu ${hhmm(peakEndInWindow(o, widget.window))} (orientacyjnie)'),
            trailing: TextButton(
              onPressed: () => _markFreed(o),
              child: const Text('Zgłosił się — wolny'),
            ),
          ),
        const Divider(height: 16),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.7,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                const Expanded(child: Text('Rezerwowi', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
                FilledButton(
                  onPressed: () => Navigator.pop(
                    context,
                    _ReservesSheetResult(overrides: _overrides, freedPeakDrivers: _freed),
                  ),
                  child: const Text('Gotowe'),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              controller: scrollController,
              children: [
                if (widget.shift == 1) _freedSection(),
                if (widget.baseReserves.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                    child: Column(
                      children: [
                        const Text(
                          'Brak rezerwowych na tej zmianie w Płachcie dla wybranego dnia.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.grey),
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: widget.onOpenPlachty,
                          icon: const Icon(Icons.groups),
                          label: const Text('Otwórz Płachty'),
                        ),
                      ],
                    ),
                  )
                else
                  for (final base in widget.baseReserves)
                    Builder(builder: (context) {
                      final r = _effective(base);
                      return ListTile(
                        leading: CircleAvatar(child: Text(r.station.code.substring(1))),
                        title: Text(r.name, style: TextStyle(color: r.blocked ? Colors.grey : null)),
                        subtitle: Text(_summary(r)),
                        trailing: const Icon(Icons.tune),
                        onTap: () => _edit(base),
                      );
                    }),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ReserveOverrideSheet extends StatefulWidget {
  final Reserve reserve;
  final List<ReliefObieg> obiegi;

  const _ReserveOverrideSheet({required this.reserve, required this.obiegi});

  @override
  State<_ReserveOverrideSheet> createState() => _ReserveOverrideSheetState();
}

class _ReserveOverrideSheetState extends State<_ReserveOverrideSheet> {
  late bool _blocked;
  late bool _rolling;
  late bool _manualOnly;
  late int? _maxJobs;
  late Set<String> _pins;
  late int? _availFrom;
  late int? _availTo;

  @override
  void initState() {
    super.initState();
    final r = widget.reserve;
    _blocked = r.blocked;
    _rolling = r.rolling;
    _manualOnly = r.manualOnly;
    _maxJobs = r.maxJobs;
    _pins = r.pins.toSet();
    _availFrom = r.availFrom;
    _availTo = r.availTo;
  }

  Future<void> _pickTime(bool from) async {
    final current = from ? _availFrom : _availTo;
    final initial = current != null
        ? TimeOfDay(hour: current ~/ 3600, minute: (current % 3600) ~/ 60)
        : const TimeOfDay(hour: 6, minute: 0);
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked == null) return;
    setState(() {
      final secs = picked.hour * 3600 + picked.minute * 60;
      if (from) {
        _availFrom = secs;
      } else {
        _availTo = secs;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.reserve;
    return DraggableScrollableSheet(
      initialChildSize: 0.7,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: Text(r.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(
                    context,
                    Reserve(
                      id: r.id,
                      name: r.name,
                      station: r.station,
                      blocked: _blocked,
                      rolling: _rolling,
                      maxJobs: _maxJobs,
                      pins: _pins.toList(),
                      manualOnly: _manualOnly,
                      availFrom: _availFrom,
                      availTo: _availTo,
                    ),
                  ),
                  child: const Text('Zapisz'),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              controller: scrollController,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                Text('${kStations[r.station]!.name} — imię/stacja edytowane w Płachtach',
                    style: const TextStyle(fontSize: 11, color: Colors.grey)),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Zablokowany'),
                  subtitle: const Text('Nie przydzielaj automatycznie'),
                  value: _blocked,
                  onChanged: (v) => setState(() => _blocked = v),
                ),
                if (r.station == BreakStation.a1)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Rezerwa ruchowa (R17)'),
                    subtitle: const Text('Zostaje pod ręką, domyślnie max 1 koło'),
                    value: _rolling,
                    onChanged: (v) => setState(() => _rolling = v),
                  ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Tylko piny'),
                  subtitle: const Text('Robi wyłącznie wybrane niżej obiegi, bez auto-doboru'),
                  value: _manualOnly,
                  onChanged: (v) => setState(() => _manualOnly = v),
                ),
                const SizedBox(height: 8),
                Text('Limit podmian', style: Theme.of(context).textTheme.titleSmall),
                Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(label: const Text('bez limitu'), selected: _maxJobs == null, onSelected: (_) => setState(() => _maxJobs = null)),
                    for (final n in [1, 2, 3])
                      ChoiceChip(label: Text('$n'), selected: _maxJobs == n, onSelected: (_) => setState(() => _maxJobs = n)),
                  ],
                ),
                const SizedBox(height: 8),
                Text('Dostępność', style: Theme.of(context).textTheme.titleSmall),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => _pickTime(true),
                        child: Text(_availFrom != null ? 'od ${hhmm(_availFrom!)}' : 'od —'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => _pickTime(false),
                        child: Text(_availTo != null ? 'do ${hhmm(_availTo!)}' : 'do —'),
                      ),
                    ),
                    if (_availFrom != null || _availTo != null)
                      IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () => setState(() {
                          _availFrom = null;
                          _availTo = null;
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text('Piny (wymuszone obiegi)', style: Theme.of(context).textTheme.titleSmall),
                Wrap(
                  spacing: 4,
                  children: widget.obiegi
                      .map((o) => FilterChip(
                            label: Text(o.id),
                            selected: _pins.contains(o.id),
                            onSelected: (v) => setState(() {
                              if (v) {
                                _pins.add(o.id);
                              } else {
                                _pins.remove(o.id);
                              }
                            }),
                          ))
                      .toList(),
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AssignmentEdit {
  final Slot? slot;
  final String? reserveId;
  final bool clear;

  /// Który wpis z listy przerw obiegu edytowano (R16: może być kilka) —
  /// zapis/usunięcie dotyka TYLKO tego wpisu; indeks poza listą = nowa,
  /// dodatkowa przerwa.
  final int index;
  const _AssignmentEdit({this.slot, this.reserveId, this.clear = false, this.index = 0});
}

class _AssignmentEditSheet extends StatefulWidget {
  final ReliefObieg obieg;
  final List<Reserve> reserves;
  final List<BreakAssignment> current;
  final BreakShiftWindow window;

  const _AssignmentEditSheet({
    required this.obieg,
    required this.reserves,
    required this.window,
    this.current = const [],
  });

  @override
  State<_AssignmentEditSheet> createState() => _AssignmentEditSheetState();
}

class _AssignmentEditSheetState extends State<_AssignmentEditSheet> {
  late List<Slot> _slots;
  Slot? _selectedSlot;
  String? _selectedReserveId;

  /// Edytowany wpis (indeks w `widget.current`); równy długości listy =
  /// dopisywanie nowej przerwy.
  int _index = 0;

  @override
  void initState() {
    super.initState();
    _slots = feasibleSlots(widget.obieg, opts: PlanOptions(window: widget.window));
    _selectEntry(0);
  }

  BreakAssignment? get _editing => _index < widget.current.length ? widget.current[_index] : null;

  // Placeholder "BRAK" (reserveId == null) zostawiony przez silnik to nie
  // jest przerwa — bez tego warunku obieg z samym placeholderem dostawał
  // "Nową, dodatkową przerwę" obok BRAK i kafelek dalej świecił na czerwono.
  bool get _canAddAnother {
    final real = widget.current.where((a) => a.reserveId != null).length;
    return real > 0 && real < kMaxBreaksPerObieg;
  }

  void _selectEntry(int index) {
    _index = index;
    final cur = _editing;
    _selectedSlot = cur == null
        ? null
        : _slots.where((s) => s.station == cur.station && s.startT == cur.startT && s.kind == cur.kind).firstOrNull;
    _selectedReserveId = cur?.reserveId;
  }

  String _entryLabel(BreakAssignment a) {
    final name = a.reserveId == null ? 'BRAK' : (widget.reserves.where((r) => r.id == a.reserveId).firstOrNull?.name ?? '?');
    return '${a.station.code} ${hhmm(a.startT)} ${a.kind.label} · $name';
  }

  List<Reserve> get _eligibleReserves =>
      widget.reserves.where((r) => !r.blocked && (_selectedSlot == null || r.station == _selectedSlot!.station)).toList();

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.75,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: Text('Obieg ${widget.obieg.id}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                ),
                if (_editing != null)
                  TextButton(
                    onPressed: () => Navigator.pop(context, _AssignmentEdit(clear: true, index: _index)),
                    child: const Text('Usuń przerwę'),
                  ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              controller: scrollController,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                // Obieg z kilkoma przerwami (R16): pisarz wybiera, KTÓRĄ
                // edytuje — bez tego wyboru arkusz pokazywał tylko pierwszą,
                // a zapis kasował pozostałe.
                if (widget.current.length > 1 || _canAddAnother) ...[
                  const Text('Która przerwa', style: TextStyle(fontWeight: FontWeight.w600)),
                  RadioGroup<int>(
                    groupValue: _index,
                    onChanged: (v) => setState(() => _selectEntry(v ?? 0)),
                    child: Column(
                      children: [
                        for (var i = 0; i < widget.current.length; i++)
                          RadioListTile<int>(dense: true, value: i, title: Text(_entryLabel(widget.current[i]))),
                        if (_canAddAnother)
                          RadioListTile<int>(
                            dense: true,
                            value: widget.current.length,
                            title: const Text('Nowa, dodatkowa przerwa'),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                const Text('Slot przerwy', style: TextStyle(fontWeight: FontWeight.w600)),
                RadioGroup<Slot>(
                  groupValue: _selectedSlot,
                  onChanged: (v) => setState(() {
                    _selectedSlot = v;
                    _selectedReserveId = null;
                  }),
                  child: Column(
                    children: _slots
                        .map((s) => RadioListTile<Slot>(
                              dense: true,
                              value: s,
                              title: Text('${s.station.code} ${hhmm(s.startT)} ${s.kind.label} (${s.durationMin}′)'),
                            ))
                        .toList(),
                  ),
                ),
                const SizedBox(height: 12),
                const Text('Rezerwowy', style: TextStyle(fontWeight: FontWeight.w600)),
                if (_selectedSlot == null)
                  const Padding(
                    padding: EdgeInsets.all(8),
                    child: Text('Wybierz najpierw slot', style: TextStyle(color: Colors.grey)),
                  )
                else if (_eligibleReserves.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(8),
                    child: Text('Brak rezerwowego na tej stacji', style: TextStyle(color: Colors.grey)),
                  )
                else
                  RadioGroup<String>(
                    groupValue: _selectedReserveId,
                    onChanged: (v) => setState(() => _selectedReserveId = v),
                    child: Column(
                      children: _eligibleReserves
                          .map((r) => RadioListTile<String>(
                                dense: true,
                                value: r.id,
                                title: Text(r.name),
                              ))
                          .toList(),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: (_selectedSlot != null && _selectedReserveId != null)
                    ? () => Navigator.pop(
                        context, _AssignmentEdit(slot: _selectedSlot, reserveId: _selectedReserveId, index: _index))
                    : null,
                child: const Text('Zapisz'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
