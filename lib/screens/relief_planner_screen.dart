import 'package:flutter/material.dart';

import '../data/repositories/schedule_repository.dart';
import '../models/day_type.dart';
import '../models/metro_line.dart';
import '../models/relief_break.dart';
import '../services/relief_engine.dart';
import '../services/relief_reserve_store.dart';
import '../services/relief_schedule_adapter.dart';
import '../services/relief_stations.dart';

/// Natywna wersja narzędzia planowania przerw (na wzór `metro-relief-planner`,
/// zachowując zasady doboru przerw z ZASADY.md — patrz [planBreaks]).
/// Dane rozkładu bierze z tej samej bazy co reszta aplikacji (zamiast
/// osobnego pliku xlsx); pula rezerwowych jest lokalna na urządzeniu.
class ReliefPlannerScreen extends StatefulWidget {
  const ReliefPlannerScreen({super.key});

  @override
  State<ReliefPlannerScreen> createState() => _ReliefPlannerScreenState();
}

class _ReliefPlannerScreenState extends State<ReliefPlannerScreen> {
  final _scheduleRepo = ScheduleRepository();
  final _adapter = ReliefScheduleAdapter();
  final _reserveStore = ReliefReserveStore();

  List<MetroLine> _lines = [];
  int? _lineId;
  DayType _dayType = DayTypeCode.fromDate(DateTime.now());
  List<ReliefObieg> _obiegi = [];
  List<Reserve> _reserves = [];
  ReliefPlan _plan = ReliefPlan.empty;
  bool _loading = true;
  bool _hasManualEdits = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    _lines = await _scheduleRepo.getLines();
    if (_lines.isNotEmpty) {
      _lineId = _lines.first.id;
      await _loadForLine();
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadForLine() async {
    final lineId = _lineId;
    if (lineId == null) return;
    setState(() => _loading = true);
    final obiegi = await _adapter.buildObiegi(lineId: lineId, dayType: _dayType.code);
    final reserves = await _reserveStore.load(lineId);
    if (!mounted) return;
    setState(() {
      _obiegi = obiegi..sort((a, b) => a.firstT.compareTo(b.firstT));
      _reserves = reserves;
      _plan = ReliefPlan.empty;
      _hasManualEdits = false;
      _loading = false;
    });
  }

  Future<void> _saveReserves() async {
    final lineId = _lineId;
    if (lineId == null) return;
    await _reserveStore.save(lineId, _reserves);
  }

  void _generatePlan() {
    try {
      final plan = planBreaks(_obiegi, _reserves);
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
        const SnackBar(content: Text('Dodaj najpierw rezerwowych (ikonka osób w górnym pasku)')),
      );
      return;
    }
    if (_obiegi.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Brak obiegów dla wybranej linii/dnia')),
      );
      return;
    }
    if (_hasManualEdits) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Wygenerować plan od nowa?'),
          content: const Text('Ręczne poprawki wprowadzone od ostatniego wygenerowania zostaną nadpisane.'),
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

  Future<void> _manageReserves() async {
    final updated = await showModalBottomSheet<List<Reserve>>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _ReservesSheet(reserves: _reserves),
    );
    if (updated == null) return;
    setState(() => _reserves = updated);
    await _saveReserves();
  }

  Future<void> _editAssignment(ReliefObieg obieg) async {
    final current = _plan.assignments[obieg.id];
    final result = await showModalBottomSheet<_AssignmentEdit>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _AssignmentEditSheet(obieg: obieg, reserves: _reserves, current: current?.firstOrNull),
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
    return Scaffold(
      appBar: AppBar(
        title: const Text('Przerwy'),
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
          : Column(
              children: [
                _buildPickers(),
                _buildSummary(),
                const Divider(height: 1),
                Expanded(
                  child: _obiegi.isEmpty
                      ? const Center(child: Text('Brak obiegów dla wybranej linii/dnia'))
                      : ListView.builder(
                          itemCount: _obiegi.length,
                          itemBuilder: (context, index) => _ObiegCard(
                            obieg: _obiegi[index],
                            assignments: _plan.assignments[_obiegi[index].id] ?? const [],
                            reserves: _reserves,
                            onTap: () => _editAssignment(_obiegi[index]),
                          ),
                        ),
                ),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _loading ? null : _confirmGenerate,
        icon: const Icon(Icons.auto_awesome),
        label: const Text('Generuj plan'),
      ),
    );
  }

  Widget _buildPickers() {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          Expanded(
            child: DropdownButtonFormField<int>(
              decoration: const InputDecoration(labelText: 'Linia'),
              initialValue: _lineId,
              items: _lines.map((l) => DropdownMenuItem(value: l.id, child: Text(l.name))).toList(),
              onChanged: (id) {
                if (id == null) return;
                setState(() => _lineId = id);
                _loadForLine();
              },
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: DropdownButtonFormField<DayType>(
              decoration: const InputDecoration(labelText: 'Typ dnia'),
              initialValue: _dayType,
              isExpanded: true,
              items: DayType.values
                  .map((d) => DropdownMenuItem(value: d, child: Text(d.label, overflow: TextOverflow.ellipsis)))
                  .toList(),
              onChanged: (d) {
                if (d == null) return;
                setState(() => _dayType = d);
                _loadForLine();
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSummary() {
    if (_reserves.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Text(
          'Brak rezerwowych — dodaj ich przez ikonkę osób w górnym pasku, żeby móc wygenerować plan.',
          style: TextStyle(color: Colors.grey),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          Text('${_obiegi.length} obiegów', style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(width: 12),
          Text('$_assignedCount obsadzonych', style: const TextStyle(color: Colors.green)),
          const SizedBox(width: 12),
          if (_plan.unassigned.isNotEmpty)
            Text('${_plan.unassigned.length} BRAK', style: const TextStyle(color: Colors.red)),
        ],
      ),
    );
  }
}

extension _FirstOrNullList<T> on List<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

class _ObiegCard extends StatelessWidget {
  final ReliefObieg obieg;
  final List<BreakAssignment> assignments;
  final List<Reserve> reserves;
  final VoidCallback onTap;

  const _ObiegCard({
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
    final loopsLabel = obieg.loops.isFinite ? obieg.loops.toStringAsFixed(1) : 'cała zm.';
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 64,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(obieg.id, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    Text('🔁$loopsLabel', style: const TextStyle(fontSize: 11, color: Colors.grey)),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: assignments.isEmpty
                    ? const Text('— brak —', style: TextStyle(color: Colors.grey))
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: assignments.map((a) {
                          final unassigned = a.reserveId == null;
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 2),
                            child: Text(
                              unassigned
                                  ? 'BRAK — sugerowane: ${a.station.code} ${hhmm(a.startT)} ${a.kind.label}'
                                  : '${a.station.code} ${hhmm(a.startT)} ${a.kind.label} (${a.durationMin}′) → '
                                      '${_reserveName(a.reserveId)}${a.crossTrack ? ' ⚠' : ''}',
                              style: TextStyle(
                                color: unassigned ? Colors.red : null,
                                fontWeight: a.manual ? FontWeight.w600 : null,
                              ),
                            ),
                          );
                        }).toList(),
                      ),
              ),
              const Icon(Icons.edit, size: 18, color: Colors.grey),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReservesSheet extends StatefulWidget {
  final List<Reserve> reserves;
  const _ReservesSheet({required this.reserves});

  @override
  State<_ReservesSheet> createState() => _ReservesSheetState();
}

class _ReservesSheetState extends State<_ReservesSheet> {
  late List<Reserve> _reserves;

  @override
  void initState() {
    super.initState();
    _reserves = List.of(widget.reserves);
  }

  Future<void> _addOrEdit({Reserve? existing}) async {
    final result = await showDialog<Reserve>(
      context: context,
      builder: (context) => _ReserveDialog(existing: existing),
    );
    if (result == null) return;
    setState(() {
      final idx = _reserves.indexWhere((r) => r.id == result.id);
      if (idx == -1) {
        _reserves.add(result);
      } else {
        _reserves[idx] = result;
      }
    });
  }

  /// Szybkie dodanie wielu rezerwowych naraz (placeholder, imię do
  /// uzupełnienia później) — zamiast klikania "Dodaj" po jednym, gdy
  /// dyspozytor zna tylko liczbę obsady na danej stacji.
  Future<void> _bulkAdd() async {
    final result = await showDialog<({BreakStation station, int count})>(
      context: context,
      builder: (context) => const _BulkAddDialog(),
    );
    if (result == null || result.count <= 0) return;
    setState(() {
      final existingAtStation = _reserves.where((r) => r.station == result.station).length;
      for (var i = 1; i <= result.count; i++) {
        final n = existingAtStation + i;
        _reserves.add(Reserve(
          id: '${DateTime.now().microsecondsSinceEpoch}_$i',
          name: 'Rezerwowy ${result.station.code}-$n',
          station: result.station,
        ));
      }
    });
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
                IconButton(
                  onPressed: _bulkAdd,
                  icon: const Icon(Icons.group_add),
                  tooltip: 'Dodaj wielu (wg liczby)',
                ),
                TextButton.icon(
                  onPressed: () => _addOrEdit(),
                  icon: const Icon(Icons.add),
                  label: const Text('Dodaj'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, _reserves),
                  child: const Text('Zapisz'),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              controller: scrollController,
              itemCount: _reserves.length,
              itemBuilder: (context, index) {
                final r = _reserves[index];
                return ListTile(
                  leading: CircleAvatar(child: Text(r.station.code.substring(1))),
                  title: Text(r.name),
                  subtitle: Text([
                    kStations[r.station]!.name,
                    if (r.blocked) 'zablokowany',
                    if (r.rolling) 'rezerwa ruchowa',
                    if (r.maxJobs != null) 'limit ${r.maxJobs}',
                  ].join(' · ')),
                  onTap: () => _addOrEdit(existing: r),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => setState(() => _reserves.removeAt(index)),
                  ),
                );
              },
            ),
          ),
        ],
      ),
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
          const Text(
            'Utworzy placeholdery ("Rezerwowy A1-1" itd.) na wybranej stacji — '
            'imiona uzupełnisz później, dotykając poszczególnych wpisów.',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
          const SizedBox(height: 16),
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

class _ReserveDialog extends StatefulWidget {
  final Reserve? existing;
  const _ReserveDialog({this.existing});

  @override
  State<_ReserveDialog> createState() => _ReserveDialogState();
}

class _ReserveDialogState extends State<_ReserveDialog> {
  late final TextEditingController _nameController;
  late BreakStation _station;
  late bool _blocked;
  late bool _rolling;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.existing?.name ?? '');
    _station = widget.existing?.station ?? BreakStation.a1;
    _blocked = widget.existing?.blocked ?? false;
    _rolling = widget.existing?.rolling ?? false;
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? 'Nowy rezerwowy' : 'Edytuj rezerwowego'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _nameController,
            decoration: const InputDecoration(labelText: 'Imię i nazwisko'),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<BreakStation>(
            decoration: const InputDecoration(labelText: 'Stacja'),
            initialValue: _station,
            items: BreakStation.values
                .map((s) => DropdownMenuItem(value: s, child: Text('${s.code} ${kStations[s]!.name}')))
                .toList(),
            onChanged: (s) => setState(() => _station = s!),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Zablokowany'),
            value: _blocked,
            onChanged: (v) => setState(() => _blocked = v),
          ),
          if (_station == BreakStation.a1)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Rezerwa ruchowa (R17)'),
              subtitle: const Text('Limit 1 koło, zostaje pod ręką'),
              value: _rolling,
              onChanged: (v) => setState(() => _rolling = v),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
        FilledButton(
          onPressed: () {
            if (_nameController.text.trim().isEmpty) return;
            Navigator.pop(
              context,
              Reserve(
                id: widget.existing?.id ?? DateTime.now().microsecondsSinceEpoch.toString(),
                name: _nameController.text.trim(),
                station: _station,
                blocked: _blocked,
                rolling: _rolling,
              ),
            );
          },
          child: const Text('Zapisz'),
        ),
      ],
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

  const _AssignmentEditSheet({required this.obieg, required this.reserves, this.current});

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
    _slots = feasibleSlots(widget.obieg);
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
