import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../data/repositories/schedule_repository.dart';
import '../models/day_type.dart';
import '../models/metro_line.dart';
import '../models/relief_break.dart';
import '../providers/directory_provider.dart';
import '../services/relief_engine.dart';
import '../services/relief_reserve_store.dart';
import '../services/relief_schedule_adapter.dart';
import '../services/relief_settings_store.dart';
import '../services/relief_stations.dart';

/// Pełna natywna wersja narzędzia planowania przerw ("Przerwy beta 2") —
/// stara się odtworzyć 100% funkcji `metro-relief-planner` (panel
/// rezerwowych ze wszystkimi ustawieniami, edycja przerwy, kolejność
/// obiegów drag&drop, opóźnienie linii, progi startu global/per-stacja/
/// per-obieg, bufor przeskoku toru, generowanie z potwierdzeniem i
/// wariantami, kopiowanie planu), zachowując szatę graficzną w duchu
/// oryginału (karty obiegów, kolorowanie wg kół, pigułki rodzaju przerwy).
/// Dane rozkładu i pula rezerwowych — jak w [ReliefPlannerScreen] — z bazy
/// tej aplikacji, nie z osobnego xlsx.
class ReliefPlannerScreenV2 extends StatefulWidget {
  const ReliefPlannerScreenV2({super.key});

  @override
  State<ReliefPlannerScreenV2> createState() => _ReliefPlannerScreenV2State();
}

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
    entry2nd: o.entry2nd,
    cleaning: o.cleaning,
  );
}

class _ReliefPlannerScreenV2State extends State<ReliefPlannerScreenV2> {
  final _scheduleRepo = ScheduleRepository();
  final _adapter = ReliefScheduleAdapter();
  final _reserveStore = ReliefReserveStore();
  final _settingsStore = ReliefSettingsStore();

  List<MetroLine> _lines = [];
  int? _lineId;
  DayType _dayType = DayTypeCode.fromDate(DateTime.now());
  List<ReliefObieg> _obiegi = [];
  List<Reserve> _reserves = [];
  ReliefSettings _settings = const ReliefSettings();
  Map<String, List<BreakAssignment>> _assignments = {};
  bool _loading = true;
  bool _planDirty = false;
  DateTime? _lastGenAt;
  int _planSeed = 0;
  String? _copyMsg;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    _lines = await _scheduleRepo.getLines();
    if (_lines.isNotEmpty) {
      _lineId = _lines.first.id;
      await _loadForLine(generate: true);
    }
    if (mounted) setState(() => _loading = false);
  }

  List<ReliefObieg> get _delayed => _settings.globalDelayMin == 0
      ? _obiegi
      : _obiegi.map((o) => _shiftObieg(o, _settings.globalDelayMin * 60)).toList();

  List<ReliefObieg> get _ordered {
    final delayed = _delayed;
    if (_settings.order.isEmpty) return delayed;
    final idx = {for (var i = 0; i < _settings.order.length; i++) _settings.order[i]: i};
    final list = [...delayed];
    list.sort((a, b) => (idx[a.id] ?? 1 << 30).compareTo(idx[b.id] ?? 1 << 30));
    return list;
  }

  List<String> _defaultOrder() => [...(_obiegi)..sort((a, b) => a.firstT.compareTo(b.firstT))].map((o) => o.id).toList();

  bool get _orderChanged {
    if (_settings.order.isEmpty) return false;
    final def = _defaultOrder();
    if (_settings.order.length != def.length) return true;
    for (var i = 0; i < def.length; i++) {
      if (_settings.order[i] != def[i]) return true;
    }
    return false;
  }

  Future<void> _loadForLine({bool generate = false}) async {
    final lineId = _lineId;
    if (lineId == null) return;
    setState(() => _loading = true);
    final obiegi = await _adapter.buildObiegi(lineId: lineId, dayType: _dayType.code);
    final reserves = await _reserveStore.load(lineId);
    final settings = await _settingsStore.load(lineId);
    if (!mounted) return;
    setState(() {
      _obiegi = obiegi;
      _reserves = reserves;
      final ids = obiegi.map((o) => o.id).toSet();
      final orderValid = settings.order.length == ids.length && settings.order.every(ids.contains);
      _settings = orderValid ? settings : settings.copyWith(order: _defaultOrder());
      _assignments = {};
      _planDirty = false;
      _loading = false;
    });
    await _saveSettings();
    if (generate) _generate();
  }

  Future<void> _saveSettings() async {
    final lineId = _lineId;
    if (lineId == null) return;
    await _settingsStore.save(lineId, _settings);
  }

  Future<void> _saveReserves() async {
    final lineId = _lineId;
    if (lineId == null) return;
    await _reserveStore.save(lineId, _reserves);
  }

  void _updateSettings(ReliefSettings Function(ReliefSettings) update, {bool regenerate = false}) {
    setState(() => _settings = update(_settings));
    _saveSettings();
    if (regenerate) _generate();
  }

  void _generate({int? seed}) {
    if (_delayed.isEmpty) return;
    final s = seed ?? _planSeed;
    try {
      final res = planBreaks(
        _delayed,
        _reserves,
        opts: PlanOptions(
          earliest: _settings.earliestStart,
          earliestByStation: _settings.earliestByStation,
          earliestByObieg: _settings.earliestByObieg,
          forcedKinds: _settings.forceKind,
          throughShiftOverride: _settings.throughShiftBy,
          entry2ndByObieg: _settings.entry2ndByObieg,
          xferBufferMin: _settings.xferBufferMin,
          peaksNotFirst: _settings.peaksNotFirst,
          seed: s,
        ),
      );
      final merged = {...res.assignments, ..._settings.manual};
      setState(() {
        _assignments = merged;
        _planDirty = false;
        _lastGenAt = DateTime.now();
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Nie udało się wygenerować planu: $e')));
    }
  }

  Future<void> _confirmGenerate() async {
    if (_reserves.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Dodaj najpierw rezerwowych (ikonka osób w górnym pasku)')),
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Przeliczyć plan od nowa?'),
        content: const Text(
          'Automatyczny przydział przerw zostanie wygenerowany ponownie wg aktualnego rozkładu, '
          'rezerwowych i ustawień — nadpisze obecny układ.\n\nRęczne korekty (✎) zostają zachowane.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Anuluj')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Przelicz (inny wariant)')),
        ],
      ),
    );
    if (ok != true) return;
    _planSeed++;
    _generate(seed: _planSeed);
  }

  void _onReservesChanged(List<Reserve> updated) {
    setState(() {
      _reserves = updated;
      if (_assignments.isNotEmpty) _planDirty = true;
    });
    _saveReserves();
  }

  void _onBreaksChange(String obiegId, List<BreakAssignment> breaks) {
    setState(() {
      _assignments = {..._assignments, obiegId: breaks};
    });
    _updateSettings((s) => s.copyWith(manual: {...s.manual, obiegId: breaks}));
  }

  void _resetManual() {
    _updateSettings((s) => s.copyWith(manual: {}));
    _generate();
  }

  void _resetOrder() {
    _updateSettings((s) => s.copyWith(order: _defaultOrder()));
  }

  void _handleDrop(String draggedId, String targetId) {
    if (draggedId == targetId) return;
    final ids = (_settings.order.isNotEmpty ? _settings.order : _ordered.map((o) => o.id).toList()).toList();
    final from = ids.indexOf(draggedId);
    final to = ids.indexOf(targetId);
    if (from < 0 || to < 0) return;
    ids.removeAt(from);
    ids.insert(to, draggedId);
    _updateSettings((s) => s.copyWith(order: ids));
  }

  void _cycleKind(String obiegId) {
    final cur = _settings.forceKind[obiegId];
    final next = <String, BreakKind>{..._settings.forceKind};
    if (cur == null) {
      next[obiegId] = BreakKind.polowka;
    } else if (cur == BreakKind.polowka) {
      next[obiegId] = BreakKind.cala;
    } else {
      next.remove(obiegId);
    }
    _updateSettings((s) => s.copyWith(forceKind: next), regenerate: true);
  }

  void _cycleThroughShift(String obiegId) {
    final cur = _settings.throughShiftBy[obiegId];
    final next = <String, bool>{..._settings.throughShiftBy};
    if (cur == null) {
      next[obiegId] = true;
    } else if (cur == true) {
      next[obiegId] = false;
    } else {
      next.remove(obiegId);
    }
    _updateSettings((s) => s.copyWith(throughShiftBy: next), regenerate: true);
  }

  void _setObiegEarliest(String obiegId, int? sec) {
    final next = <String, int>{..._settings.earliestByObieg};
    if (sec == null) {
      next.remove(obiegId);
    } else {
      next[obiegId] = sec;
    }
    _updateSettings((s) => s.copyWith(earliestByObieg: next));
  }

  void _setDriverStart(String obiegId, int? sec) {
    final next = <String, int>{..._settings.entry2ndByObieg};
    if (sec == null) {
      next.remove(obiegId);
    } else {
      next[obiegId] = sec;
    }
    _updateSettings((s) => s.copyWith(entry2ndByObieg: next));
  }

  Future<void> _copyPlan() async {
    String resName(String? id) {
      if (id == null) return 'BRAK';
      final r = _reserves.where((r) => r.id == id).firstOrNull;
      return r?.name ?? id;
    }

    final lines = <String>[];
    for (final o in _ordered) {
      final list = (_assignments[o.id] ?? []).toList()..sort((a, b) => a.startT.compareTo(b.startT));
      final k = o.loops.isFinite ? '${o.loops.toStringAsFixed(1)} kół' : 'całozmianowy';
      final brk = list.isEmpty
          ? '— brak —'
          : list.map((a) => '${a.kind.label}@${a.station.code} ${hhmm(a.startT)} ${resName(a.reserveId)}').join('  |  ');
      lines.add('${o.id} ($k): $brk');
    }
    final eq = <String, double>{};
    for (final list in _assignments.values) {
      for (final a in list) {
        if (a.reserveId != null) eq[a.reserveId!] = (eq[a.reserveId!] ?? 0) + a.kind.calaEq;
      }
    }
    lines.add('');
    lines.add('— obciążenie rezerwowych (koła) —');
    for (final r in _reserves) {
      lines.add('${r.station.code} ${r.name}: ${(eq[r.id] ?? 0).toStringAsFixed(1)}/3');
    }
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (!mounted) return;
    setState(() => _copyMsg = 'skopiowano ✓');
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copyMsg = null);
    });
  }

  Future<void> _clearAllMemory() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('⚠ Wyczyścić całą pamięć?'),
        content: const Text(
          'To nieodwracalnie usunie z tego urządzenia: rezerwowych i ich ustawienia, ręczne korekty '
          'przerw, kolejność, opóźnienie i progi godzin dla tej linii. Rozkład zostanie wczytany na '
          'nowo z bazy aplikacji.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Anuluj')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Tak, wyczyść wszystko'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final lineId = _lineId;
    if (lineId != null) {
      await _reserveStore.save(lineId, []);
      await _settingsStore.save(lineId, const ReliefSettings());
    }
    await _loadForLine(generate: true);
  }

  Future<void> _manageReserves() async {
    final updated = await showModalBottomSheet<List<Reserve>>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _ReservePanelSheet(reserves: _reserves, obiegIds: _ordered.map((o) => o.id).toList()),
    );
    if (updated == null) return;
    _onReservesChanged(updated);
  }

  Future<void> _editObieg(ReliefObieg obieg) async {
    final result = await showModalBottomSheet<List<BreakAssignment>>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _ObiegEditSheet(
        obieg: obieg,
        breaks: _assignments[obieg.id] ?? const [],
        reserves: _reserves,
        assignments: _assignments,
        earliestOverride: _settings.earliestByObieg[obieg.id],
        globalEarliest: _settings.earliestStart,
        onEarliestChange: (sec) => _setObiegEarliest(obieg.id, sec),
        driverStartOverride: _settings.entry2ndByObieg[obieg.id],
        onDriverStartChange: (sec) => _setDriverStart(obieg.id, sec),
      ),
    );
    if (result == null) return;
    _onBreaksChange(obieg.id, result);
  }

  int get _coveredCount => _obiegi.where((o) => (_assignments[o.id] ?? []).any((a) => a.reserveId != null)).length;
  int get _plannedJobs => _assignments.values.expand((l) => l).where((a) => a.reserveId != null).length;
  Map<String, int> get _brakByStation {
    final out = <String, int>{};
    for (final o in _obiegi) {
      final list = _assignments[o.id] ?? [];
      if (list.any((a) => a.reserveId != null)) continue;
      final st = list.where((a) => a.reserveId == null).firstOrNull?.station.code ?? '?';
      out[st] = (out[st] ?? 0) + 1;
    }
    out.remove('?');
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.of(context).size.width > 900;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Przerwy (beta 2)'),
        actions: [
          IconButton(
            icon: const Icon(Icons.people),
            tooltip: 'Rezerwowi',
            onPressed: _loading ? null : _manageReserves,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Row(
              children: [
                Expanded(
                  child: Column(
                    children: [
                      _buildToolbar(),
                      _buildSummary(),
                      const Divider(height: 1),
                      Expanded(child: _buildGrid()),
                    ],
                  ),
                ),
                if (wide)
                  SizedBox(
                    width: 340,
                    child: _ReservePanel(
                      reserves: _reserves,
                      onChange: _onReservesChanged,
                      obiegIds: _ordered.map((o) => o.id).toList(),
                      assignmentsByReserve: _byReserve(),
                    ),
                  ),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _loading ? null : _confirmGenerate,
        icon: Icon(_planDirty ? Icons.autorenew : Icons.auto_awesome),
        label: Text(_planDirty ? 'Generuj plan •' : 'Generuj plan'),
        backgroundColor: _planDirty ? Colors.orange : null,
      ),
    );
  }

  Map<String, List<BreakAssignment>> _byReserve() {
    final m = <String, List<BreakAssignment>>{};
    for (final list in _assignments.values) {
      for (final a in list) {
        if (a.reserveId != null) (m[a.reserveId!] ??= []).add(a);
      }
    }
    for (final k in m.keys) {
      m[k]!.sort((a, b) => a.startT.compareTo(b.startT));
    }
    return m;
  }

  Widget _buildToolbar() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Wrap(
        spacing: 10,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 130,
            child: DropdownButtonFormField<int>(
              decoration: const InputDecoration(labelText: 'Linia', isDense: true),
              initialValue: _lineId,
              items: _lines.map((l) => DropdownMenuItem(value: l.id, child: Text(l.name))).toList(),
              onChanged: (id) {
                if (id == null) return;
                setState(() => _lineId = id);
                _loadForLine(generate: true);
              },
            ),
          ),
          SizedBox(
            width: 150,
            child: DropdownButtonFormField<DayType>(
              decoration: const InputDecoration(labelText: 'Typ dnia', isDense: true),
              initialValue: _dayType,
              isExpanded: true,
              items:
                  DayType.values.map((d) => DropdownMenuItem(value: d, child: Text(d.label, overflow: TextOverflow.ellipsis))).toList(),
              onChanged: (d) {
                if (d == null) return;
                setState(() => _dayType = d);
                _loadForLine(generate: true);
              },
            ),
          ),
          _numberField(
            label: '⏱ opóźnienie (min)',
            value: _settings.globalDelayMin,
            onChanged: (v) => _updateSettings((s) => s.copyWith(globalDelayMin: v), regenerate: true),
          ),
          _timeField(
            label: '⏰ zacznij od',
            seconds: _settings.earliestStart,
            onChanged: (sec) => _updateSettings((s) => s.copyWith(earliestStart: sec), regenerate: true),
          ),
          _numberField(
            label: '⚠ przeskok toru (min)',
            value: _settings.xferBufferMin,
            onChanged: (v) => _updateSettings((s) => s.copyWith(xferBufferMin: v < 0 ? 0 : v), regenerate: true),
          ),
          FilterChip(
            label: const Text('nie zaczynaj od szczytów'),
            selected: _settings.peaksNotFirst,
            onSelected: (v) => _updateSettings((s) => s.copyWith(peaksNotFirst: v), regenerate: true),
          ),
          _buildStationEarliestButton(),
          SizedBox(
            width: 100,
            child: DropdownButtonFormField<int>(
              decoration: const InputDecoration(labelText: '▦ kolumny', isDense: true),
              initialValue: _settings.columns,
              items: [3, 4, 5, 6, 8, 10].map((c) => DropdownMenuItem(value: c, child: Text('$c'))).toList(),
              onChanged: (c) {
                if (c != null) _updateSettings((s) => s.copyWith(columns: c));
              },
            ),
          ),
          SizedBox(
            width: 110,
            child: DropdownButtonFormField<double>(
              decoration: const InputDecoration(labelText: '🔍 czcionka', isDense: true),
              initialValue: _settings.fontScale,
              items: const [1.0, 1.15, 1.3, 1.5, 1.75, 2.0]
                  .map((f) => DropdownMenuItem(value: f, child: Text('${(f * 100).round()}%')))
                  .toList(),
              onChanged: (f) {
                if (f != null) _updateSettings((s) => s.copyWith(fontScale: f));
              },
            ),
          ),
          if (_settings.manual.isNotEmpty)
            OutlinedButton(onPressed: _resetManual, child: const Text('Reset korekt')),
          OutlinedButton.icon(
            onPressed: _copyPlan,
            icon: const Icon(Icons.copy_all, size: 16),
            label: const Text('Kopiuj plan'),
          ),
          if (_copyMsg != null) Text(_copyMsg!, style: const TextStyle(color: Colors.green)),
          if (_orderChanged) OutlinedButton(onPressed: _resetOrder, child: const Text('Reset kolejności')),
          OutlinedButton.icon(
            onPressed: _clearAllMemory,
            icon: const Icon(Icons.cleaning_services, size: 16),
            label: const Text('Wyczyść pamięć'),
          ),
          if (!wide())
            OutlinedButton.icon(
              onPressed: _manageReserves,
              icon: const Icon(Icons.people, size: 16),
              label: Text('Rezerwowi (${_reserves.length})'),
            ),
        ],
      ),
    );
  }

  bool wide() => MediaQuery.of(context).size.width > 900;

  Widget _numberField({required String label, required int value, required void Function(int) onChanged}) =>
      _NumberField(label: label, value: value, onChanged: onChanged);

  Widget _timeField({required String label, required int seconds, required void Function(int) onChanged}) {
    return SizedBox(
      width: 140,
      child: InkWell(
        onTap: () async {
          final t = await showTimePicker(
            context: context,
            initialTime: TimeOfDay(hour: seconds ~/ 3600, minute: (seconds % 3600) ~/ 60),
          );
          if (t != null) onChanged(t.hour * 3600 + t.minute * 60);
        },
        child: InputDecorator(
          decoration: InputDecoration(labelText: label, isDense: true),
          child: Text(hhmm(seconds)),
        ),
      ),
    );
  }

  Widget _buildStationEarliestButton() {
    return OutlinedButton(
      onPressed: () async {
        await showDialog<void>(
          context: context,
          builder: (context) => _StationEarliestDialog(
            values: _settings.earliestByStation,
            globalValue: _settings.earliestStart,
            onChanged: (map) => _updateSettings((s) => s.copyWith(earliestByStation: map), regenerate: true),
          ),
        );
      },
      child: const Text('zacznij od: per stacja'),
    );
  }

  Widget _buildSummary() {
    final brak = _brakByStation;
    final brakLabel = brak.entries.map((e) => '${e.key}×${e.value}').join(', ');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        children: [
          Text('${_obiegi.length} obiegów', style: const TextStyle(fontWeight: FontWeight.w600)),
          Text('$_coveredCount obsadzonych', style: const TextStyle(color: Colors.green)),
          if (_obiegi.length - _coveredCount > 0)
            Text('${_obiegi.length - _coveredCount} BRAK${brakLabel.isNotEmpty ? " ($brakLabel)" : ""}',
                style: const TextStyle(color: Colors.red)),
          Text('$_plannedJobs podmian', style: const TextStyle(color: Colors.grey)),
          if (_settings.globalDelayMin != 0)
            Text('linia +${_settings.globalDelayMin} min', style: const TextStyle(color: Colors.red)),
          if (_lastGenAt != null)
            Text('✓ ${_lastGenAt!.hour.toString().padLeft(2, '0')}:${_lastGenAt!.minute.toString().padLeft(2, '0')}:'
                '${_lastGenAt!.second.toString().padLeft(2, '0')}', style: const TextStyle(color: Colors.grey, fontSize: 12)),
          const Text('przeciągaj karty, by zmienić kolejność', style: TextStyle(color: Colors.grey, fontSize: 12)),
        ],
      ),
    );
  }

  Widget _buildGrid() {
    if (_obiegi.isEmpty) {
      return const Center(child: Text('Brak obiegów dla wybranej linii/dnia'));
    }
    final ordered = _ordered;
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(_settings.fontScale)),
      child: GridView.builder(
        padding: const EdgeInsets.all(6),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: _settings.columns,
          mainAxisSpacing: 6,
          crossAxisSpacing: 6,
          childAspectRatio: 0.62,
        ),
        itemCount: ordered.length,
        itemBuilder: (context, index) {
          final o = ordered[index];
          return DragTarget<String>(
            onWillAcceptWithDetails: (details) => details.data != o.id,
            onAcceptWithDetails: (details) => _handleDrop(details.data, o.id),
            builder: (context, candidateData, rejectedData) {
              final isTarget = candidateData.isNotEmpty;
              return LongPressDraggable<String>(
                data: o.id,
                feedback: Material(
                  color: Colors.transparent,
                  child: SizedBox(
                    width: 160,
                    child: _ObiegCard(
                      obieg: o,
                      breaks: _assignments[o.id] ?? const [],
                      reserves: _reserves,
                      forceKind: _settings.forceKind[o.id],
                      throughShiftOverride: _settings.throughShiftBy[o.id],
                      trainNo: _settings.trainNumbers[o.id],
                      dragging: true,
                      onTap: () {},
                      onCycleKind: () {},
                      onToggleThroughShift: () {},
                      onTrainChange: (_) {},
                    ),
                  ),
                ),
                childWhenDragging: Opacity(opacity: 0.3, child: _cardFor(o)),
                child: Container(
                  decoration: isTarget
                      ? BoxDecoration(border: Border.all(color: Theme.of(context).colorScheme.primary, width: 2))
                      : null,
                  child: _cardFor(o),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _cardFor(ReliefObieg o) => _ObiegCard(
        obieg: o,
        breaks: _assignments[o.id] ?? const [],
        reserves: _reserves,
        forceKind: _settings.forceKind[o.id],
        throughShiftOverride: _settings.throughShiftBy[o.id],
        trainNo: _settings.trainNumbers[o.id],
        onTap: () => _editObieg(o),
        onCycleKind: () => _cycleKind(o.id),
        onToggleThroughShift: () => _cycleThroughShift(o.id),
        onTrainChange: (v) => _updateSettings((s) => s.copyWith(trainNumbers: {...s.trainNumbers, o.id: v})),
      );
}

/// Pole liczbowe z WŁASNYM, stabilnym kontrolerem — poprzednia wersja
/// tworzyła nowy TextEditingController przy każdym build() rodzica, więc
/// dowolny inny setState na ekranie (np. timer _copyMsg, przeciąganie karty)
/// w trakcie pisania cichcem kasował nie wysłany jeszcze tekst. Kontroler
/// odświeżamy tylko, gdy [value] naprawdę zmienił się z zewnątrz.
class _NumberField extends StatefulWidget {
  final String label;
  final int value;
  final void Function(int) onChanged;

  const _NumberField({required this.label, required this.value, required this.onChanged});

  @override
  State<_NumberField> createState() => _NumberFieldState();
}

class _NumberFieldState extends State<_NumberField> {
  late final _controller = TextEditingController(text: widget.value.toString());

  @override
  void didUpdateWidget(covariant _NumberField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value && _controller.text != widget.value.toString()) {
      _controller.text = widget.value.toString();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 150,
      child: TextField(
        controller: _controller,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(labelText: widget.label, isDense: true),
        onSubmitted: (v) => widget.onChanged(int.tryParse(v) ?? widget.value),
        onEditingComplete: () => widget.onChanged(int.tryParse(_controller.text) ?? widget.value),
      ),
    );
  }
}

extension _FirstOrNullList<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

class _StationEarliestDialog extends StatefulWidget {
  final Map<BreakStation, int> values;
  final int globalValue;
  final void Function(Map<BreakStation, int>) onChanged;
  const _StationEarliestDialog({required this.values, required this.globalValue, required this.onChanged});

  @override
  State<_StationEarliestDialog> createState() => _StationEarliestDialogState();
}

class _StationEarliestDialogState extends State<_StationEarliestDialog> {
  late Map<BreakStation, int> _values;

  @override
  void initState() {
    super.initState();
    _values = Map.of(widget.values);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Zacznij od — per stacja'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: BreakStation.values.map((s) {
          final v = _values[s];
          return Row(
            children: [
              SizedBox(width: 48, child: Text(s.code)),
              Expanded(
                child: InkWell(
                  onTap: () async {
                    final t = await showTimePicker(
                      context: context,
                      initialTime: TimeOfDay(
                        hour: (v ?? widget.globalValue) ~/ 3600,
                        minute: ((v ?? widget.globalValue) % 3600) ~/ 60,
                      ),
                    );
                    if (t != null) setState(() => _values[s] = t.hour * 3600 + t.minute * 60);
                  },
                  child: InputDecorator(
                    decoration: const InputDecoration(isDense: true),
                    child: Text(v != null ? hhmm(v) : '(${hhmm(widget.globalValue)})'),
                  ),
                ),
              ),
              if (v != null)
                IconButton(icon: const Icon(Icons.close, size: 16), onPressed: () => setState(() => _values.remove(s))),
            ],
          );
        }).toList(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
        FilledButton(
          onPressed: () {
            widget.onChanged(_values);
            Navigator.pop(context);
          },
          child: const Text('Zapisz'),
        ),
      ],
    );
  }
}

const Map<BreakKind, String> _kindShort = {
  BreakKind.cala: 'CAŁA',
  BreakKind.godzinka: '1H',
  BreakKind.polowka: 'POŁ',
  BreakKind.szczeniak: 'SZCZ',
};

class _ObiegCard extends StatelessWidget {
  final ReliefObieg obieg;
  final List<BreakAssignment> breaks;
  final List<Reserve> reserves;
  final BreakKind? forceKind;
  final bool? throughShiftOverride;
  final String? trainNo;
  final bool dragging;
  final VoidCallback onTap;
  final VoidCallback onCycleKind;
  final VoidCallback onToggleThroughShift;
  final void Function(String) onTrainChange;

  const _ObiegCard({
    required this.obieg,
    required this.breaks,
    required this.reserves,
    required this.forceKind,
    required this.throughShiftOverride,
    required this.trainNo,
    this.dragging = false,
    required this.onTap,
    required this.onCycleKind,
    required this.onToggleThroughShift,
    required this.onTrainChange,
  });

  @override
  Widget build(BuildContext context) {
    final effThrough = throughShiftOverride ?? obieg.throughShift;
    final loopColor = effThrough
        ? Colors.blue
        : (obieg.loops.isFinite && obieg.loops <= 4 ? Colors.red : Colors.green);
    final sorted = [...breaks]..sort((a, b) => a.startT.compareTo(b.startT));
    final exit = obieg.events.isNotEmpty ? obieg.events.last : null;

    return Card(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: loopColor.withValues(alpha: 0.5)),
      ),
      child: InkWell(
        onTap: dragging ? null : onTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(obieg.id, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                  const SizedBox(width: 3),
                  Expanded(
                    child: Text(
                      trainNo?.isNotEmpty == true ? trainNo! : '',
                      style: const TextStyle(fontSize: 9, color: Colors.grey),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  InkWell(
                    onTap: onCycleKind,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 0),
                      decoration: BoxDecoration(
                        color: forceKind != null ? Colors.deepPurple.withValues(alpha: 0.2) : null,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        forceKind == BreakKind.polowka ? '½' : (forceKind == BreakKind.cala ? 'C' : '·'),
                        style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                ],
              ),
              InkWell(
                onTap: onToggleThroughShift,
                child: Row(
                  children: [
                    Icon(Icons.autorenew, size: 10, color: loopColor),
                    Text(
                      effThrough ? 'cała zm.' : obieg.loops.toStringAsFixed(1),
                      style: TextStyle(fontSize: 10, color: loopColor, fontWeight: FontWeight.w600),
                    ),
                    if (throughShiftOverride != null) const Text(' ✋', style: TextStyle(fontSize: 9)),
                  ],
                ),
              ),
              const SizedBox(height: 2),
              Expanded(
                child: sorted.isEmpty
                    ? const Center(child: Text('— brak —', style: TextStyle(color: Colors.grey, fontSize: 11)))
                    : ListView(
                        physics: const NeverScrollableScrollPhysics(),
                        children: sorted.map((a) {
                          final brak = a.reserveId == null;
                          final reserve = a.reserveId != null ? reserves.where((r) => r.id == a.reserveId).firstOrNull : null;
                          return Container(
                            margin: const EdgeInsets.only(bottom: 2),
                            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                            decoration: BoxDecoration(
                              color: brak ? Colors.red.withValues(alpha: 0.08) : Colors.green.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Text(_kindShort[a.kind]!, style: const TextStyle(fontSize: 8, fontWeight: FontWeight.bold)),
                                    const SizedBox(width: 3),
                                    Text(hhmm(a.startT), style: const TextStyle(fontSize: 9)),
                                    const SizedBox(width: 3),
                                    Expanded(
                                      child: Text('${a.station.code} ${a.dir.label}',
                                          style: const TextStyle(fontSize: 8, color: Colors.grey), overflow: TextOverflow.ellipsis),
                                    ),
                                    if (a.crossTrack) const Text('⚠', style: TextStyle(fontSize: 9)),
                                  ],
                                ),
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        reserve?.name ?? '⚠ BRAK',
                                        style: TextStyle(fontSize: 9, color: brak ? Colors.red : null),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    if (a.manual) const Icon(Icons.edit, size: 8, color: Colors.grey),
                                  ],
                                ),
                              ],
                            ),
                          );
                        }).toList(),
                      ),
              ),
              if (exit != null)
                Text(
                  obieg.cleaning ? '🧹 sprzątanie ${exit.station.code} ${hhmm(exit.t)}' : 'zjazd ${hhmm(exit.t)}',
                  style: const TextStyle(fontSize: 8, color: Colors.grey),
                  overflow: TextOverflow.ellipsis,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ObiegEditSheet extends StatefulWidget {
  final ReliefObieg obieg;
  final List<BreakAssignment> breaks;
  final List<Reserve> reserves;
  final Map<String, List<BreakAssignment>> assignments;
  final int? earliestOverride;
  final int globalEarliest;
  final void Function(int?) onEarliestChange;
  final int? driverStartOverride;
  final void Function(int?) onDriverStartChange;

  const _ObiegEditSheet({
    required this.obieg,
    required this.breaks,
    required this.reserves,
    required this.assignments,
    required this.earliestOverride,
    required this.globalEarliest,
    required this.onEarliestChange,
    required this.driverStartOverride,
    required this.onDriverStartChange,
  });

  @override
  State<_ObiegEditSheet> createState() => _ObiegEditSheetState();
}

class _ObiegEditSheetState extends State<_ObiegEditSheet> {
  late List<BreakAssignment> _breaks;

  @override
  void initState() {
    super.initState();
    _breaks = [...widget.breaks]..sort((a, b) => a.startT.compareTo(b.startT));
  }

  Map<String, List<BreakAssignment>> get _byReserve {
    final m = <String, List<BreakAssignment>>{};
    for (final list in widget.assignments.values) {
      for (final a in list) {
        if (a.reserveId != null) (m[a.reserveId!] ??= []).add(a);
      }
    }
    return m;
  }

  Future<void> _addBreak() async {
    final driverStart = widget.driverStartOverride ?? widget.obieg.entry2nd;
    final slots = feasibleSlots(widget.obieg, opts: PlanOptions(entry2ndByObieg: {widget.obieg.id: driverStart}));
    if (slots.isEmpty) return;
    final s = slots.first;
    setState(() {
      _breaks = [
        ..._breaks,
        BreakAssignment(
          obiegId: widget.obieg.id,
          station: s.station,
          dir: s.dir,
          startT: s.startT,
          kind: s.kind,
          durationMin: s.durationMin,
          manual: true,
        ),
      ];
    });
  }

  void _removeBreak(int i) => setState(() => _breaks.removeAt(i));

  void _updateBreak(int i, BreakAssignment a) => setState(() => _breaks[i] = a);

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.85,
      minChildSize: 0.5,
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
                TextButton.icon(onPressed: _addBreak, icon: const Icon(Icons.add), label: const Text('przerwa')),
                FilledButton(onPressed: () => Navigator.pop(context, _breaks), child: const Text('Zapisz')),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              controller: scrollController,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              itemCount: _breaks.length + 1,
              itemBuilder: (context, index) {
                if (index == _breaks.length) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: _ObiegLevelSettings(
                      obieg: widget.obieg,
                      earliestOverride: widget.earliestOverride,
                      globalEarliest: widget.globalEarliest,
                      onEarliestChange: widget.onEarliestChange,
                      driverStartOverride: widget.driverStartOverride,
                      onDriverStartChange: widget.onDriverStartChange,
                    ),
                  );
                }
                return _BreakEditorCard(
                  obieg: widget.obieg,
                  assignment: _breaks[index],
                  reserves: widget.reserves,
                  byReserve: _byReserve,
                  driverStartOverride: widget.driverStartOverride,
                  onChange: (a) => _updateBreak(index, a),
                  onRemove: () => _removeBreak(index),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _ObiegLevelSettings extends StatelessWidget {
  final ReliefObieg obieg;
  final int? earliestOverride;
  final int globalEarliest;
  final void Function(int?) onEarliestChange;
  final int? driverStartOverride;
  final void Function(int?) onDriverStartChange;

  const _ObiegLevelSettings({
    required this.obieg,
    required this.earliestOverride,
    required this.globalEarliest,
    required this.onEarliestChange,
    required this.driverStartOverride,
    required this.onDriverStartChange,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        const Text('Ustawienia obiegu', style: TextStyle(fontWeight: FontWeight.w600)),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Najwcześniej (ten obieg)'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                onPressed: () async {
                  final base = earliestOverride ?? globalEarliest;
                  final t = await showTimePicker(
                    context: context,
                    initialTime: TimeOfDay(hour: base ~/ 3600, minute: (base % 3600) ~/ 60),
                  );
                  if (t != null) onEarliestChange(t.hour * 3600 + t.minute * 60);
                },
                child: Text(earliestOverride != null ? hhmm(earliestOverride!) : '(globalny)'),
              ),
              if (earliestOverride != null)
                IconButton(icon: const Icon(Icons.close, size: 16), onPressed: () => onEarliestChange(null)),
            ],
          ),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Rozpoczęcie pracy (2. zmiana)'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                onPressed: () async {
                  final base = driverStartOverride ?? obieg.entry2nd;
                  final t = await showTimePicker(
                    context: context,
                    initialTime: TimeOfDay(hour: base ~/ 3600, minute: (base % 3600) ~/ 60),
                  );
                  if (t != null) onDriverStartChange(t.hour * 3600 + t.minute * 60);
                },
                child: Text(hhmm(driverStartOverride ?? obieg.entry2nd)),
              ),
              if (driverStartOverride != null)
                IconButton(icon: const Icon(Icons.close, size: 16), onPressed: () => onDriverStartChange(null)),
            ],
          ),
        ),
      ],
    );
  }
}

class _BreakEditorCard extends StatelessWidget {
  final ReliefObieg obieg;
  final BreakAssignment assignment;
  final List<Reserve> reserves;
  final Map<String, List<BreakAssignment>> byReserve;
  final int? driverStartOverride;
  final void Function(BreakAssignment) onChange;
  final VoidCallback onRemove;

  const _BreakEditorCard({
    required this.obieg,
    required this.assignment,
    required this.reserves,
    required this.byReserve,
    required this.driverStartOverride,
    required this.onChange,
    required this.onRemove,
  });

  BreakAssignment? _conflictAt(String rid, int startT, int durMin) {
    final end = startT + durMin * 60;
    for (final b in byReserve[rid] ?? const <BreakAssignment>[]) {
      if (b.obiegId == obieg.id && b.startT == assignment.startT) continue;
      if (startT < b.endT && b.startT < end) return b;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final driverStart = driverStartOverride ?? obieg.entry2nd;
    final slots = feasibleSlots(obieg, opts: PlanOptions(entry2ndByObieg: {obieg.id: driverStart}));
    final stationReserves = reserves.where((r) => r.station == assignment.station).toList();
    final currentConflict = assignment.reserveId != null
        ? _conflictAt(assignment.reserveId!, assignment.startT, assignment.durationMin)
        : null;

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DropdownButtonFormField<Slot>(
              decoration: const InputDecoration(labelText: 'Slot przerwy', isDense: true),
              initialValue: slots
                  .where((s) => s.startT == assignment.startT && s.station == assignment.station && s.kind == assignment.kind)
                  .firstOrNull,
              isExpanded: true,
              items: slots
                  .map((s) => DropdownMenuItem(
                        value: s,
                        child: Text('${hhmm(s.startT)} · ${s.station.code} · ${s.kind.label} → ${s.dir.label}',
                            overflow: TextOverflow.ellipsis),
                      ))
                  .toList(),
              onChanged: (s) {
                if (s == null) return;
                onChange(BreakAssignment(
                  obiegId: obieg.id,
                  station: s.station,
                  dir: s.dir,
                  startT: s.startT,
                  kind: s.kind,
                  durationMin: s.durationMin,
                  reserveId: assignment.reserveId,
                  manual: true,
                ));
              },
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              decoration: InputDecoration(labelText: 'Rezerwowy (stacja ${assignment.station.code})', isDense: true),
              initialValue: assignment.reserveId,
              isExpanded: true,
              items: [
                const DropdownMenuItem(value: null, child: Text('— BRAK —')),
                ...stationReserves.map((r) {
                  final c = _conflictAt(r.id, assignment.startT, assignment.durationMin);
                  return DropdownMenuItem(
                    value: r.id,
                    child: Text(
                      c != null ? '${r.name} — zajęty ${hhmm(c.startT)}–${hhmm(c.endT)} (${c.obiegId})' : r.name,
                      overflow: TextOverflow.ellipsis,
                    ),
                  );
                }),
              ],
              onChanged: (rid) => onChange(assignment.copyWith(reserveId: () => rid, manual: true)),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: assignment.crossTrack,
              onChanged: (v) => onChange(assignment.copyWith(crossTrack: v ?? false, manual: true)),
              title: const Text('⚠ Przeciwny tor — łapię pociąg z drugiego peronu (~5 min)', style: TextStyle(fontSize: 12)),
            ),
            if (stationReserves.isEmpty)
              Text('⚠ Brak rezerwowych na stacji ${assignment.station.code} — dodaj ich w panelu rezerwowych.',
                  style: const TextStyle(color: Colors.orange, fontSize: 12)),
            if (currentConflict != null)
              Text(
                '⚠ Ten rezerwowy ma już przerwę ${currentConflict.obiegId} ${hhmm(currentConflict.startT)}–'
                '${hhmm(currentConflict.endT)} — upewnij się, że zdąży.',
                style: const TextStyle(color: Colors.orange, fontSize: 12),
              ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(onPressed: onRemove, child: const Text('Usuń przerwę')),
            ),
          ],
        ),
      ),
    );
  }
}

/// Panel rezerwowych jako stały panel boczny (szerokie ekrany).
class _ReservePanel extends StatelessWidget {
  final List<Reserve> reserves;
  final void Function(List<Reserve>) onChange;
  final List<String> obiegIds;
  final Map<String, List<BreakAssignment>> assignmentsByReserve;

  const _ReservePanel({
    required this.reserves,
    required this.onChange,
    required this.obiegIds,
    required this.assignmentsByReserve,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      elevation: 2,
      child: _ReservePanelBody(
        reserves: reserves,
        onChange: onChange,
        obiegIds: obiegIds,
        assignmentsByReserve: assignmentsByReserve,
        embedded: true,
      ),
    );
  }
}

class _ReservePanelSheet extends StatelessWidget {
  final List<Reserve> reserves;
  final List<String> obiegIds;
  const _ReservePanelSheet({required this.reserves, required this.obiegIds});

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.85,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) => _ReservePanelBody(
        reserves: reserves,
        onChange: (r) => Navigator.pop(context, r),
        obiegIds: obiegIds,
        assignmentsByReserve: const {},
        scrollController: scrollController,
      ),
    );
  }
}

class _ReservePanelBody extends StatefulWidget {
  final List<Reserve> reserves;
  final void Function(List<Reserve>) onChange;
  final List<String> obiegIds;
  final Map<String, List<BreakAssignment>> assignmentsByReserve;
  final ScrollController? scrollController;
  final bool embedded;

  const _ReservePanelBody({
    required this.reserves,
    required this.onChange,
    required this.obiegIds,
    required this.assignmentsByReserve,
    this.scrollController,
    this.embedded = false,
  });

  @override
  State<_ReservePanelBody> createState() => _ReservePanelBodyState();
}

class _ReservePanelBodyState extends State<_ReservePanelBody> {
  late List<Reserve> _reserves;
  String? _openCfg;

  @override
  void initState() {
    super.initState();
    _reserves = List.of(widget.reserves);
  }

  void _update(String id, Reserve Function(Reserve) f) {
    setState(() => _reserves = _reserves.map((r) => r.id == id ? f(r) : r).toList());
    if (!widget.embedded) return;
    widget.onChange(_reserves);
  }

  void _commit() {
    if (widget.embedded) return;
    widget.onChange(_reserves);
  }

  Future<void> _addForStation(BreakStation station) async {
    final contacts = context.read<DirectoryProvider>().contacts;
    if (contacts.isEmpty) {
      // best-effort — jeśli spis nie jest jeszcze wczytany, nadal można wpisać nazwisko ręcznie
      unawaited(context.read<DirectoryProvider>().loadContacts());
    }
    final result = await showDialog<Reserve>(
      context: context,
      builder: (context) => _AddReserveDialog(station: station),
    );
    if (result == null) return;
    setState(() => _reserves = [..._reserves, result]);
    widget.onChange(_reserves);
  }

  Future<void> _bulkAdd() async {
    final result = await showDialog<({BreakStation station, int count})>(
      context: context,
      builder: (context) => const _BulkAddDialog(),
    );
    if (result == null || result.count <= 0) return;
    setState(() {
      final existing = _reserves.where((r) => r.station == result.station).length;
      for (var i = 1; i <= result.count; i++) {
        _reserves = [
          ..._reserves,
          Reserve(
            id: '${DateTime.now().microsecondsSinceEpoch}_$i',
            name: 'Rezerwowy ${result.station.code}-${existing + i}',
            station: result.station,
          ),
        ];
      }
    });
    widget.onChange(_reserves);
  }

  void _remove(String id) {
    setState(() => _reserves = _reserves.where((r) => r.id != id).toList());
    widget.onChange(_reserves);
  }

  @override
  Widget build(BuildContext context) {
    final content = ListView(
      controller: widget.scrollController,
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            const Expanded(child: Text('Rezerwowi na stacjach', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
            IconButton(icon: const Icon(Icons.group_add), tooltip: 'Dodaj wielu', onPressed: _bulkAdd),
            if (!widget.embedded)
              FilledButton(onPressed: _commit, child: const Text('Zapisz')),
          ],
        ),
        Text('Razem: ${_reserves.length} rezerwowych', style: const TextStyle(color: Colors.grey, fontSize: 12)),
        const SizedBox(height: 8),
        for (final st in BreakStation.values) _buildStationSection(st),
      ],
    );
    return widget.embedded ? content : SafeArea(child: content);
  }

  Widget _buildStationSection(BreakStation st) {
    final here = _reserves.where((r) => r.station == st).toList();
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(st.code, style: const TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(width: 6),
                Text(kStations[st]!.name, style: const TextStyle(color: Colors.grey)),
                const Spacer(),
                Text('${here.length}', style: const TextStyle(fontWeight: FontWeight.bold)),
              ],
            ),
            for (final r in here) _buildReserveTile(r),
            TextButton.icon(
              onPressed: () => _addForStation(st),
              icon: const Icon(Icons.add, size: 16),
              label: const Text('Dodaj rezerwowego'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReserveTile(Reserve r) {
    final jobs = widget.assignmentsByReserve[r.id] ?? const <BreakAssignment>[];
    final loadEq = jobs.fold<double>(0, (s, a) => s + a.kind.calaEq);
    final cfgOpen = _openCfg == r.id;
    return Column(
      children: [
        ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Row(
            children: [
              Expanded(
                child: Text(
                  r.name,
                  style: TextStyle(decoration: r.blocked ? TextDecoration.lineThrough : null),
                ),
              ),
              if (r.pins.isNotEmpty) Text('📌${r.pins.length}', style: const TextStyle(fontSize: 11)),
              if (r.rolling) const Text('⟳1', style: TextStyle(fontSize: 11, color: Colors.orange)),
              if (r.maxJobs != null) Text('≤${r.maxJobs}', style: const TextStyle(fontSize: 11)),
            ],
          ),
          subtitle: Text('${jobs.length}× · ${(loadEq * 10).round() / 10}/3', style: const TextStyle(fontSize: 11)),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: Icon(Icons.settings, size: 18, color: cfgOpen ? Theme.of(context).colorScheme.primary : null),
                onPressed: () => setState(() => _openCfg = cfgOpen ? null : r.id),
              ),
              IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => _remove(r.id)),
            ],
          ),
        ),
        if (jobs.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 8, bottom: 4),
            child: Wrap(
              spacing: 4,
              children: jobs
                  .map((a) => Chip(
                        label: Text('${a.obiegId}${a.crossTrack ? " ⚠" : ""}', style: const TextStyle(fontSize: 10)),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ))
                  .toList(),
            ),
          ),
        if (cfgOpen) _buildConfigBox(r),
        const Divider(height: 1),
      ],
    );
  }

  Widget _buildConfigBox(Reserve r) {
    return Container(
      padding: const EdgeInsets.all(8),
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(color: Colors.grey.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(6)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Wyklucz z podmian (standby)', style: TextStyle(fontSize: 13)),
            value: r.blocked,
            onChanged: (v) => _update(r.id, (x) => x.copyWith(blocked: v ?? false)),
          ),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Tylko moje obiegi (bez auto)', style: TextStyle(fontSize: 13)),
            value: r.manualOnly,
            onChanged: (v) => _update(r.id, (x) => x.copyWith(manualOnly: v ?? false)),
          ),
          if (r.station == BreakStation.a1)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('Rezerwa ruchowa (limit 1 koło, R17)', style: TextStyle(fontSize: 13)),
              value: r.rolling,
              onChanged: (v) => _update(r.id, (x) => x.copyWith(rolling: v ?? false)),
            ),
          Row(
            children: [
              const Expanded(child: Text('Max podmian', style: TextStyle(fontSize: 13))),
              SizedBox(
                width: 80,
                child: TextFormField(
                  initialValue: r.maxJobs?.toString() ?? '',
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(isDense: true, hintText: 'bez limitu'),
                  onFieldSubmitted: (v) =>
                      _update(r.id, (x) => x.copyWith(maxJobs: () => v.isEmpty ? null : int.tryParse(v))),
                ),
              ),
            ],
          ),
          Row(
            children: [
              const Expanded(child: Text('Pracuje od', style: TextStyle(fontSize: 13))),
              TextButton(
                onPressed: () async {
                  final t = await showTimePicker(context: context, initialTime: const TimeOfDay(hour: 14, minute: 0));
                  if (t != null) _update(r.id, (x) => x.copyWith(availFrom: () => t.hour * 3600 + t.minute * 60));
                },
                child: Text(r.availFrom != null ? hhmm(r.availFrom!) : '—'),
              ),
              if (r.availFrom != null)
                IconButton(icon: const Icon(Icons.close, size: 14), onPressed: () => _update(r.id, (x) => x.copyWith(availFrom: () => null))),
            ],
          ),
          Row(
            children: [
              const Expanded(child: Text('Pracuje do', style: TextStyle(fontSize: 13))),
              TextButton(
                onPressed: () async {
                  final t = await showTimePicker(context: context, initialTime: const TimeOfDay(hour: 20, minute: 0));
                  if (t != null) _update(r.id, (x) => x.copyWith(availTo: () => t.hour * 3600 + t.minute * 60));
                },
                child: Text(r.availTo != null ? hhmm(r.availTo!) : '—'),
              ),
              if (r.availTo != null)
                IconButton(icon: const Icon(Icons.close, size: 14), onPressed: () => _update(r.id, (x) => x.copyWith(availTo: () => null))),
            ],
          ),
          const Text('Autoryzacje (tabor)', style: TextStyle(fontSize: 13)),
          Wrap(
            spacing: 4,
            children: TrainType.values
                .map((t) => FilterChip(
                      label: Text(t.label, style: const TextStyle(fontSize: 11)),
                      visualDensity: VisualDensity.compact,
                      selected: r.auth.contains(t),
                      onSelected: (sel) {
                        final next = [...r.auth];
                        if (sel) {
                          next.add(t);
                        } else {
                          next.remove(t);
                        }
                        _update(r.id, (x) => x.copyWith(auth: next));
                      },
                    ))
                .toList(),
          ),
          TextFormField(
            initialValue: r.authNote ?? '',
            decoration: const InputDecoration(labelText: 'Opis autoryzacji', isDense: true),
            onFieldSubmitted: (v) => _update(r.id, (x) => x.copyWith(authNote: () => v.isEmpty ? null : v)),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              const Expanded(child: Text('Obiegi do podmiany', style: TextStyle(fontSize: 13))),
              DropdownButton<String>(
                hint: const Text('+ dodaj…'),
                items: widget.obiegIds
                    .where((id) => !r.pins.contains(id))
                    .map((id) => DropdownMenuItem(value: id, child: Text(id)))
                    .toList(),
                onChanged: (id) {
                  if (id != null) _update(r.id, (x) => x.copyWith(pins: [...x.pins, id]));
                },
              ),
            ],
          ),
          if (r.pins.isNotEmpty)
            Wrap(
              spacing: 4,
              children: r.pins
                  .map((id) => Chip(
                        label: Text('📌$id', style: const TextStyle(fontSize: 10)),
                        visualDensity: VisualDensity.compact,
                        onDeleted: () => _update(r.id, (x) => x.copyWith(pins: x.pins.where((p) => p != id).toList())),
                      ))
                  .toList(),
            ),
        ],
      ),
    );
  }
}

class _AddReserveDialog extends StatefulWidget {
  final BreakStation station;
  const _AddReserveDialog({required this.station});

  @override
  State<_AddReserveDialog> createState() => _AddReserveDialogState();
}

class _AddReserveDialogState extends State<_AddReserveDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final contacts = context.watch<DirectoryProvider>().contacts;
    return AlertDialog(
      title: Text('Dodaj rezerwowego (${widget.station.code})'),
      content: Autocomplete<String>(
        optionsBuilder: (v) {
          if (v.text.isEmpty) return const Iterable<String>.empty();
          final q = v.text.toLowerCase();
          return contacts.where((c) => c.fullName.toLowerCase().contains(q)).map((c) => c.fullName).take(8);
        },
        onSelected: (name) => _controller.text = name,
        fieldViewBuilder: (context, controller, focusNode, onSubmit) {
          _controller.text = controller.text;
          return TextField(
            controller: controller,
            focusNode: focusNode,
            decoration: const InputDecoration(labelText: 'Imię i nazwisko', hintText: 'zacznij pisać, by wyszukać w spisie'),
            onChanged: (v) => _controller.text = v,
          );
        },
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
        FilledButton(
          onPressed: () {
            final name = _controller.text.trim();
            if (name.isEmpty) return;
            Navigator.pop(
              context,
              Reserve(
                id: DateTime.now().microsecondsSinceEpoch.toString(),
                name: name,
                station: widget.station,
              ),
            );
          },
          child: const Text('Dodaj'),
        ),
      ],
    );
  }
}

class _BulkAddDialog extends StatefulWidget {
  const _BulkAddDialog();

  @override
  State<_BulkAddDialog> createState() => _BulkAddDialogState();
}

class _BulkAddDialogState extends State<_BulkAddDialog> {
  BreakStation _station = BreakStation.a1;
  final _countController = TextEditingController(text: '1');

  @override
  void dispose() {
    _countController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Dodaj wielu rezerwowych'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DropdownButtonFormField<BreakStation>(
            decoration: const InputDecoration(labelText: 'Stacja'),
            initialValue: _station,
            items: BreakStation.values
                .map((s) => DropdownMenuItem(value: s, child: Text('${s.code} ${kStations[s]!.name}')))
                .toList(),
            onChanged: (s) => setState(() => _station = s!),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _countController,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Liczba rezerwowych'),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
        FilledButton(
          onPressed: () {
            final count = int.tryParse(_countController.text.trim()) ?? 0;
            if (count <= 0) return;
            Navigator.pop(context, (station: _station, count: count));
          },
          child: const Text('Dodaj'),
        ),
      ],
    );
  }
}

void unawaited(Future<void> future) {}
