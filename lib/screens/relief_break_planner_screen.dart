import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../data/repositories/schedule_repository.dart';
import '../data/repositories/shift_repository.dart';
import '../models/day_type.dart';
import '../models/relief_break.dart';
import '../models/relief_roster.dart';
import '../services/relief_delay_estimate.dart';
import '../services/relief_engine.dart';
import '../services/relief_roster_reserve_adapter.dart';
import '../services/relief_roster_sync_service.dart';
import '../services/relief_schedule_adapter.dart';
import '../services/relief_shift_window.dart';
import '../services/relief_stations.dart';
import 'duty_roster_screen.dart';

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
  final _shiftRepo = ShiftRepository();

  int? _lineId;
  DateTime _date = DateTime.now();
  int _shift = 2;
  List<ReliefObieg> _obiegi = [];
  List<Reserve> _baseReserves = [];
  List<String> _rosterWarnings = [];
  final Map<String, Reserve> _overrides = {};
  List<Reserve> _freedPeakDrivers = [];
  ReliefPlan _plan = ReliefPlan.empty;
  bool _loading = true;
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

  Future<void> _init() async {
    final lines = await _scheduleRepo.getLines();
    _lineId = lines.where((l) => l.name == _lineName).map((l) => l.id).firstOrNull;
    if (_lineId != null) await _loadAll();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadAll() async {
    final lineId = _lineId;
    if (lineId == null) return;
    setState(() => _loading = true);
    final dateKey = DateFormat('yyyy-MM-dd').format(_date);
    final obiegiFuture = _adapter.buildObiegi(lineId: lineId, dayType: _dayType.code, window: _window);
    final rosterFuture = _rosterSync.get(line: _lineName, date: dateKey);
    final delayFuture = estimateLineDelayMinutes(_shiftRepo, lineName: _lineName);
    final obiegi = await obiegiFuture;
    final ReliefRoster? roster = await rosterFuture;
    final suggestedDelay = await delayFuture;
    final rosterResult = roster == null ? RosterReserveResult.empty : reservesFromRoster(roster, shift: _shift);
    if (!mounted) return;
    setState(() {
      _obiegi = obiegi..sort((a, b) => a.firstT.compareTo(b.firstT));
      _baseReserves = rosterResult.reserves;
      _rosterWarnings = rosterResult.warnings;
      _overrides.clear();
      _freedPeakDrivers = [];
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
  /// osobę, jej przerwy posortowane chronologicznie, karty posortowane po
  /// starcie NAJWCZEŚNIEJSZEJ przerwy danej osoby (na życzenie).
  List<_ReserveSummary> get _reserveSummaries {
    final byReserve = <String, List<_ReserveJob>>{};
    for (final entry in _plan.assignments.entries) {
      for (final a in entry.value) {
        if (a.reserveId == null) continue;
        (byReserve[a.reserveId!] ??= []).add(_ReserveJob(obiegId: entry.key, startT: a.startT, endT: a.endT));
      }
    }
    final result = byReserve.entries.map((e) {
      final jobs = [...e.value]..sort((a, b) => a.startT.compareTo(b.startT));
      final name = _reserves.where((r) => r.id == e.key).firstOrNull?.name ?? '?';
      return _ReserveSummary(name: name, jobs: jobs);
    }).toList()
      ..sort((a, b) => a.jobs.first.startT.compareTo(b.jobs.first.startT));
    return result;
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
        freedPeakDrivers: _freedPeakDrivers,
        onOpenPlachty: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DutyRosterScreen())),
      ),
    );
    if (result == null) return;
    setState(() {
      _overrides
        ..clear()
        ..addAll(result.overrides);
      _freedPeakDrivers = result.freedPeakDrivers;
    });
  }

  Future<void> _editAssignment(ReliefObieg obieg) async {
    final current = _plan.assignments[obieg.id];
    final result = await showModalBottomSheet<_AssignmentEdit>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _AssignmentEditSheet(
        obieg: obieg,
        reserves: _reserves,
        current: current?.firstOrNull,
        window: _window,
      ),
    );
    if (result == null) return;
    setState(() {
      if (result.clear) {
        _plan.assignments.remove(obieg.id);
      } else if (result.slot != null && result.reserveId != null) {
        _plan.assignments[obieg.id] = [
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
        ];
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
                                  (context, index) => _ReserveSummaryCard(summary: _reserveSummaries[index]),
                                  childCount: _reserveSummaries.length,
                                ),
                              ),
                              const SliverToBoxAdapter(child: SizedBox(height: 80)),
                            ],
                          ],
                        ),
                ),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _loading ? null : _confirmGenerate,
        icon: const Icon(Icons.auto_awesome),
        label: const Text('Generuj'),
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
          if (_suggestedDelayMin != null && _suggestedDelayMin != _delayMin)
            Text(
              'Podpowiedź z aktywnych służb: $_suggestedDelayMin′',
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
          if (_rosterWarnings.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(_rosterWarnings.join(' '), style: const TextStyle(fontSize: 11, color: Colors.orange)),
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
  const _ReserveJob({required this.obiegId, required this.startT, required this.endT});
}

/// Plan jednego rezerwowego — jego przerwy, już posortowane chronologicznie
/// (patrz `_reserveSummaries`).
class _ReserveSummary {
  final String name;
  final List<_ReserveJob> jobs;
  const _ReserveSummary({required this.name, required this.jobs});
}

/// Karta jednego rezerwowego w sekcji "Podział na maszynistów" — imię,
/// potem każdy obieg z godziną startu i zakończenia jego przerwy.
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
              summary.jobs.map((j) => '${j.obiegId} (${hhmm(j.startT)}–${hhmm(j.endT)})').join(', '),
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

/// Bufor na wyjazd na STP, wyłączenie pociągu i dojście do Kabat — TYLKO
/// domyślny punkt startowy (patrz uwaga maszynisty: zjazd wg rozkładu nie
/// jest tym samym co realna dostępność, a odstawienie bywa gdzie indziej niż
/// rozkład sugeruje) — dalej w pełni edytowalny w [_FreedPeakDriverDialog],
/// zwłaszcza gdy stacja docelowa to nie Kabaty (dodatkowy czas dojazdu).
const int _stpExitBufferSec = 30 * 60;

class _ReservesSheet extends StatefulWidget {
  final List<Reserve> baseReserves;
  final Map<String, Reserve> overrides;
  final List<ReliefObieg> obiegi;
  final List<String> warnings;
  final int shift;
  final List<Reserve> freedPeakDrivers;
  final VoidCallback onOpenPlachty;

  const _ReservesSheet({
    required this.baseReserves,
    required this.overrides,
    required this.obiegi,
    required this.warnings,
    required this.shift,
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

  List<ReliefObieg> get _eligibleFinishedPeaks => widget.obiegi
      .where((o) =>
          o.type == ObiegType.s &&
          !o.throughShift &&
          o.loops.isFinite &&
          !_freed.any((f) => f.id == 'freed:${o.id}'))
      .toList();

  Future<void> _markFreed(ReliefObieg obieg) async {
    final result = await showDialog<Reserve>(
      context: context,
      builder: (context) => _FreedPeakDriverDialog(obieg: obieg),
    );
    if (result == null) return;
    setState(() => _freed.add(result));
  }

  Future<void> _editFreed(Reserve existing) async {
    final obiegId = existing.id.startsWith('freed:') ? existing.id.substring(6) : null;
    final obieg = widget.obiegi.where((o) => o.id == obiegId).firstOrNull;
    if (obieg == null) {
      setState(() => _freed.removeWhere((f) => f.id == existing.id));
      return;
    }
    final result = await showDialog<Reserve>(
      context: context,
      builder: (context) => _FreedPeakDriverDialog(obieg: obieg, existing: existing),
    );
    if (result == null) return;
    setState(() {
      if (result.id == '_remove_') {
        _freed.removeWhere((f) => f.id == existing.id);
      } else {
        final idx = _freed.indexWhere((f) => f.id == existing.id);
        if (idx != -1) _freed[idx] = result;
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
            'Oznacz ręcznie, dopiero gdy wiadomo, że dany szczyt faktycznie się skończył — '
            'zjazd wg rozkładu to nie to samo co realna dostępność (odstawienie bywa gdzie '
            'indziej, dojście z STP do Kabat i ew. dalej trwa swoje).',
            style: TextStyle(fontSize: 11, color: Colors.grey),
          ),
        ),
        for (final r in _freed)
          ListTile(
            dense: true,
            leading: CircleAvatar(child: Text(r.station.code.substring(1))),
            title: Text(r.name),
            subtitle: Text('${kStations[r.station]!.name} · wolny od ${hhmm(r.availFrom ?? 0)}'),
            trailing: const Icon(Icons.tune),
            onTap: () => _editFreed(r),
          ),
        for (final o in eligible)
          ListTile(
            dense: true,
            leading: const Icon(Icons.directions_walk),
            title: Text('${o.id} — zjazd wg rozkładu ${hhmm(o.lastT)}'),
            trailing: TextButton(
              onPressed: () => _markFreed(o),
              child: const Text('Oznacz jako wolnego'),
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

/// Oznaczenie maszynisty ze skończonego szczytu jako wolnego, na jedną
/// przerwę (zawsze dokładnie jedną — [Reserve.maxJobs] = 1, nie dokłada się
/// przy nadmiarze rezerw). Domyślne "wolny od" = zjazd wg rozkładu + 30 min
/// (wyłączenie na STP, dojście do Kabat) — w pełni edytowalne, bo realny
/// czas zależy od tego, gdzie skład faktycznie stanął i na którą stację
/// maszynista ma dojść.
class _FreedPeakDriverDialog extends StatefulWidget {
  final ReliefObieg obieg;
  final Reserve? existing;

  const _FreedPeakDriverDialog({required this.obieg, this.existing});

  @override
  State<_FreedPeakDriverDialog> createState() => _FreedPeakDriverDialogState();
}

class _FreedPeakDriverDialogState extends State<_FreedPeakDriverDialog> {
  late final TextEditingController _nameController;
  late BreakStation _station;
  late int _availFromSec;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _nameController = TextEditingController(text: e?.name ?? '');
    _station = e?.station ?? BreakStation.a1;
    _availFromSec = e?.availFrom ?? (widget.obieg.lastT + _stpExitBufferSec);
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: (_availFromSec ~/ 3600) % 24, minute: (_availFromSec % 3600) ~/ 60),
    );
    if (picked == null) return;
    setState(() => _availFromSec = picked.hour * 3600 + picked.minute * 60);
  }

  @override
  Widget build(BuildContext context) {
    final defaultName = 'Maszynista ${widget.obieg.id}';
    return AlertDialog(
      title: Text('${widget.obieg.id} — wolny maszynista'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Zjazd wg rozkładu: ${hhmm(widget.obieg.lastT)}', style: const TextStyle(fontSize: 12, color: Colors.grey)),
          const SizedBox(height: 8),
          TextField(
            controller: _nameController,
            decoration: InputDecoration(labelText: 'Imię i nazwisko (opcjonalnie)', hintText: defaultName),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<BreakStation>(
            decoration: const InputDecoration(labelText: 'Stacja docelowa'),
            initialValue: _station,
            items: BreakStation.values
                .map((s) => DropdownMenuItem(value: s, child: Text('${s.code} ${kStations[s]!.name}')))
                .toList(),
            onChanged: (s) => setState(() => _station = s!),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Text('Wolny od: '),
              TextButton(onPressed: _pickTime, child: Text(hhmm(_availFromSec))),
            ],
          ),
          if (_station != BreakStation.a1)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text(
                'Stacja inna niż Kabaty — doliczony czas dojazdu, sprawdź "wolny od".',
                style: TextStyle(fontSize: 11, color: Colors.orange),
              ),
            ),
        ],
      ),
      actions: [
        if (widget.existing != null)
          TextButton(
            onPressed: () => Navigator.pop(
              context,
              Reserve(id: '_remove_', name: '', station: _station),
            ),
            child: const Text('Usuń', style: TextStyle(color: Colors.red)),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            Reserve(
              id: 'freed:${widget.obieg.id}',
              name: _nameController.text.trim().isEmpty ? defaultName : _nameController.text.trim(),
              station: _station,
              maxJobs: 1,
              availFrom: _availFromSec,
            ),
          ),
          child: const Text('Zapisz'),
        ),
      ],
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
  const _AssignmentEdit({this.slot, this.reserveId, this.clear = false});
}

class _AssignmentEditSheet extends StatefulWidget {
  final ReliefObieg obieg;
  final List<Reserve> reserves;
  final BreakAssignment? current;
  final BreakShiftWindow window;

  const _AssignmentEditSheet({
    required this.obieg,
    required this.reserves,
    required this.window,
    this.current,
  });

  @override
  State<_AssignmentEditSheet> createState() => _AssignmentEditSheetState();
}

class _AssignmentEditSheetState extends State<_AssignmentEditSheet> {
  late List<Slot> _slots;
  Slot? _selectedSlot;
  String? _selectedReserveId;

  @override
  void initState() {
    super.initState();
    _slots = feasibleSlots(widget.obieg, opts: PlanOptions(window: widget.window));
    final cur = widget.current;
    if (cur != null) {
      _selectedSlot = _slots
          .where((s) => s.station == cur.station && s.startT == cur.startT && s.kind == cur.kind)
          .firstOrNull;
      _selectedReserveId = cur.reserveId;
    }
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
                if (widget.current != null)
                  TextButton(
                    onPressed: () => Navigator.pop(context, const _AssignmentEdit(clear: true)),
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
                    ? () => Navigator.pop(context, _AssignmentEdit(slot: _selectedSlot, reserveId: _selectedReserveId))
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
