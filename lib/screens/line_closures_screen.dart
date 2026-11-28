import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../data/repositories/schedule_repository.dart';
import '../models/capability.dart';
import '../models/line_closure.dart';
import '../models/metro_line.dart';
import '../models/station.dart';
import '../providers/auth_provider.dart';
import '../providers/shift_provider.dart';
import '../services/line_closure_sync_service.dart';

/// Przegląd zamkniętych odcinków linii — widoczny dla każdego (żeby wszyscy
/// wiedzieli o aktualnym rozjeździe ruchu), ale zgłaszanie/kończenie
/// WYŁĄCZNIE z uprawnieniem "zarządzanie ruchem" ([Capability.manageTraffic],
/// patrz firestore.rules) — w odróżnieniu od ograniczeń prędkości nie ma tu
/// zgłoszeń "oczekujących" od pozostałych.
class LineClosuresScreen extends StatefulWidget {
  const LineClosuresScreen({super.key});

  @override
  State<LineClosuresScreen> createState() => _LineClosuresScreenState();
}

class _LineClosuresScreenState extends State<LineClosuresScreen> {
  final _sync = LineClosureSyncService();
  final _scheduleRepo = ScheduleRepository();
  static const _lineNames = ['M1', 'M2'];
  late String _selectedLine;
  List<MetroLine> _lines = [];
  List<Station> _stations = [];

  @override
  void initState() {
    super.initState();
    final activeLine = context.read<ShiftProvider>().activeShift?.lineName;
    _selectedLine = activeLine != null && _lineNames.contains(activeLine)
        ? activeLine
        : _lineNames.first;
    _load();
  }

  Future<void> _load() async {
    final lines = await _scheduleRepo.getLines();
    if (!mounted) return;
    setState(() => _lines = lines);
    await _loadStations();
  }

  Future<void> _loadStations() async {
    final matching = _lines.where((l) => l.name == _selectedLine);
    if (matching.isEmpty) return;
    final stations = await _scheduleRepo.getStations(matching.first.id!);
    if (!mounted) return;
    setState(() => _stations = stations);
  }

  Future<void> _selectLine(String line) async {
    setState(() => _selectedLine = line);
    await _loadStations();
  }

  // Pytamy o uprawnienie, nie o stanowisko: zamknięcie odcinka zgłasza ten,
  // kto zarządza ruchem (np. dyspozytor, inspektor) — kto dokładnie, mówi
  // tabela kPositionCapabilities, a reguły Firestore sprawdzają to samo.
  bool get _canModerate =>
      context.read<AuthProvider>().appUser?.can(Capability.manageTraffic) ?? false;

  Future<void> _reportClosure() async {
    final appUser = context.read<AuthProvider>().appUser;
    if (appUser == null || _stations.length < 2) return;
    final result = await showDialog<({String from, String to, String reason})>(
      context: context,
      builder: (_) => _ReportClosureDialog(stations: _stations),
    );
    if (result == null) return;
    await _sync.create(
      LineClosure(
        id: '',
        line: _selectedLine,
        fromStationCode: result.from,
        toStationCode: result.to,
        reason: result.reason,
        createdByUid: appUser.uid,
        createdByName: appUser.displayName,
        createdAt: DateTime.now(),
      ),
    );
  }

  Future<void> _clearClosure(LineClosure closure) async {
    final appUser = context.read<AuthProvider>().appUser;
    await _sync.clear(
      closure.id,
      clearedByUid: appUser?.uid ?? '',
      clearedByName: appUser?.displayName ?? '',
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Zamknięcia odcinków'),
        actions: [
          if (_canModerate)
            IconButton(
              icon: const Icon(Icons.add_road),
              tooltip: 'Zgłoś zamknięcie odcinka',
              onPressed: _reportClosure,
            ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: Wrap(
              spacing: 8,
              children: _lineNames
                  .map(
                    (l) => ChoiceChip(
                      label: Text(l),
                      selected: _selectedLine == l,
                      onSelected: (_) => _selectLine(l),
                    ),
                  )
                  .toList(),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: StreamBuilder<List<LineClosure>>(
              stream: _sync.watchAllForLine(_selectedLine),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        'Błąd wczytywania zamknięć: ${snapshot.error}',
                        style: const TextStyle(color: Colors.red),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  );
                }
                final closures = snapshot.data ?? [];
                if (closures.isEmpty) {
                  return const Center(
                    child: Text('Brak zgłoszonych zamknięć'),
                  );
                }
                return ListView.builder(
                  itemCount: closures.length,
                  itemBuilder: (context, index) => _ClosureTile(
                    closure: closures[index],
                    canModerate: _canModerate,
                    onClear: () => _clearClosure(closures[index]),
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

class _ReportClosureDialog extends StatefulWidget {
  final List<Station> stations;

  const _ReportClosureDialog({required this.stations});

  @override
  State<_ReportClosureDialog> createState() => _ReportClosureDialogState();
}

class _ReportClosureDialogState extends State<_ReportClosureDialog> {
  String? _from;
  String? _to;
  final _reasonController = TextEditingController();

  @override
  void dispose() {
    _reasonController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Zgłoś zamknięcie odcinka'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DropdownButtonFormField<String>(
            decoration: const InputDecoration(labelText: 'Od stacji'),
            initialValue: _from,
            isExpanded: true,
            items: widget.stations
                .map((s) => DropdownMenuItem(value: s.code, child: Text(s.name)))
                .toList(),
            onChanged: (code) => setState(() => _from = code),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            decoration: const InputDecoration(labelText: 'Do stacji'),
            initialValue: _to,
            isExpanded: true,
            items: widget.stations
                .map((s) => DropdownMenuItem(value: s.code, child: Text(s.name)))
                .toList(),
            onChanged: (code) => setState(() => _to = code),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _reasonController,
            decoration: const InputDecoration(labelText: 'Powód'),
            maxLines: 2,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Anuluj'),
        ),
        FilledButton(
          onPressed: _from == null || _to == null || _from == _to
              ? null
              : () => Navigator.pop(context, (
                  from: _from!,
                  to: _to!,
                  reason: _reasonController.text.trim(),
                )),
          child: const Text('Zgłoś'),
        ),
      ],
    );
  }
}

class _ClosureTile extends StatelessWidget {
  final LineClosure closure;
  final bool canModerate;
  final VoidCallback onClear;

  const _ClosureTile({
    required this.closure,
    required this.canModerate,
    required this.onClear,
  });

  bool get _isActive => closure.status == LineClosureStatus.active;

  @override
  Widget build(BuildContext context) {
    final dateFormat = DateFormat('dd.MM HH:mm');
    final statusColor = _isActive ? Colors.red : Colors.grey;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.block, color: statusColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${closure.fromStationCode}–${closure.toStationCode}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                Text(
                  _isActive ? 'Aktywne' : 'Zakończone',
                  style: TextStyle(
                    color: statusColor,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Zgłosił: ${closure.createdByName} · ${dateFormat.format(closure.createdAt)}',
            ),
            if (closure.reason.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(closure.reason),
            ],
            if (canModerate && _isActive) ...[
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: onClear,
                child: const Text('Zakończ zamknięcie'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
