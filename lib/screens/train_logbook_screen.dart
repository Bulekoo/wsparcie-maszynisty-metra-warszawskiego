import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../data/repositories/incident_repository.dart';
import '../models/incident.dart';
import '../providers/auth_provider.dart';
import '../services/incident_sync_service.dart';

class _FaultThread {
  final Incident fault;
  final List<Incident> resolutions;
  _FaultThread(this.fault, this.resolutions);
  bool get isOpen => resolutions.isEmpty;
}

/// Książka pokładowa jednego składu: chronologiczny dziennik zgłoszeń
/// usterek i ich usunięć. Zanim maszynista śmiało wyjedzie danym składem,
/// sprawdza tu, czy każda zgłoszona usterka ma dopisany wpis "usunięto" —
/// jeśli nie, sam też może/musi taki wpis dodać (patrz żądanie użytkownika).
class TrainLogbookScreen extends StatefulWidget {
  final String trainNumber;
  final String modelGroup;
  final List<String> cars;

  const TrainLogbookScreen({
    super.key,
    required this.trainNumber,
    required this.modelGroup,
    required this.cars,
  });

  @override
  State<TrainLogbookScreen> createState() => _TrainLogbookScreenState();
}

class _TrainLogbookScreenState extends State<TrainLogbookScreen> {
  final _syncService = IncidentSyncService();
  bool _isLoading = true;
  String? _errorMessage;
  List<Incident> _entries = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      final entries = await _syncService.fetchForTrain(widget.trainNumber);
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Nie udało się wczytać książki pokładowej';
        _isLoading = false;
      });
    }
  }

  List<_FaultThread> get _threads {
    final faults = _entries.where((e) => !e.isResolution).toList();
    final resolutions = _entries.where((e) => e.isResolution).toList();
    final threads = faults.map((f) {
      final matches = resolutions.where((r) => r.resolvesIncidentId == f.firestoreId).toList();
      return _FaultThread(f, matches);
    }).toList();
    threads.sort((a, b) => b.fault.timestamp.compareTo(a.fault.timestamp));
    return threads;
  }

  Future<void> _addFault() async {
    final result = await showDialog<Incident>(
      context: context,
      builder: (context) => _FaultEntryDialog(
        trainNumber: widget.trainNumber,
        modelGroup: widget.modelGroup,
        cars: widget.cars,
      ),
    );
    if (result == null) return;
    await _saveEntry(result);
  }

  Future<void> _resolveFault(Incident fault) async {
    final result = await showDialog<Incident>(
      context: context,
      builder: (context) => _ResolutionEntryDialog(fault: fault),
    );
    if (result == null) return;
    await _saveEntry(result);
  }

  /// Ten sam wzorzec co IncidentProvider.addIncident: zapis lokalny +
  /// best-effort próba synchronizacji od razu (jeśli się nie uda, dogoni ją
  /// przy następnym IncidentProvider.loadIncidents/syncPendingFor, bo to ta
  /// sama tabela lokalna).
  Future<void> _saveEntry(Incident incident) async {
    final appUser = context.read<AuthProvider>().appUser;
    if (appUser == null) return;
    setState(() => _entries = [..._entries, incident]);
    try {
      final repository = IncidentRepository();
      final localId = await repository.addIncident(incident);
      try {
        await _syncService.push(incident, reporterId: appUser.uid, reporterName: appUser.displayName);
        await repository.markSynced(localId);
      } catch (_) {
        // Brak sieci — zsynchronizuje się później jak zwykłe zgłoszenia.
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Nie udało się zapisać wpisu')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Skład ${widget.trainNumber}')),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _errorMessage != null
              ? Center(child: Text(_errorMessage!))
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    children: [
                      _buildStatusBanner(),
                      const SizedBox(height: 12),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: _threads.isEmpty
                            ? const Padding(
                                padding: EdgeInsets.symmetric(vertical: 40),
                                child: Center(child: Text('Brak wpisów w książce tego składu')),
                              )
                            : Column(children: _threads.map(_buildThreadCard).toList()),
                      ),
                      const SizedBox(height: 80),
                    ],
                  ),
                ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addFault,
        icon: const Icon(Icons.add_alert),
        label: const Text('Zgłoś usterkę'),
      ),
    );
  }

  Widget _buildStatusBanner() {
    final openCount = _threads.where((t) => t.isOpen).length;
    final hasOpen = openCount > 0;
    final color = hasOpen ? Colors.red : Colors.green;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color),
      ),
      child: Row(
        children: [
          Icon(hasOpen ? Icons.warning_amber_rounded : Icons.check_circle, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              hasOpen
                  ? 'Nierozwiązane usterki: $openCount — sprawdź przed jazdą'
                  : 'Brak otwartych usterek — można eksploatować skład',
              style: TextStyle(fontWeight: FontWeight.bold, color: color),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildThreadCard(_FaultThread thread) {
    final dateFormat = DateFormat('dd.MM.yyyy HH:mm');
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  thread.isOpen ? Icons.error_outline : Icons.check_circle_outline,
                  color: thread.isOpen ? Colors.red : Colors.green,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(thread.fault.description, style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              [
                thread.fault.severity.label,
                if (thread.fault.affectedCars.isNotEmpty) 'wagony ${thread.fault.affectedCars.join(', ')}',
                if (thread.fault.reporterName != null) thread.fault.reporterName!,
                dateFormat.format(thread.fault.timestamp),
              ].join(' · '),
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
            for (final r in thread.resolutions) ...[
              const Divider(height: 16),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.check, size: 16, color: Colors.green),
                  const SizedBox(width: 6),
                  Expanded(child: Text(r.description, style: const TextStyle(fontSize: 12))),
                ],
              ),
              Text(
                [if (r.reporterName != null) r.reporterName!, dateFormat.format(r.timestamp)].join(' · '),
                style: const TextStyle(fontSize: 10, color: Colors.grey),
              ),
            ],
            if (thread.isOpen) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton.icon(
                  onPressed: () => _resolveFault(thread.fault),
                  icon: const Icon(Icons.check, size: 16),
                  label: const Text('Oznacz jako usuniętą'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _FaultEntryDialog extends StatefulWidget {
  final String trainNumber;
  final String modelGroup;
  final List<String> cars;

  const _FaultEntryDialog({required this.trainNumber, required this.modelGroup, required this.cars});

  @override
  State<_FaultEntryDialog> createState() => _FaultEntryDialogState();
}

class _FaultEntryDialogState extends State<_FaultEntryDialog> {
  final _descriptionController = TextEditingController();
  IncidentSeverity _severity = IncidentSeverity.medium;
  final Set<String> _selectedCars = {};

  @override
  void dispose() {
    _descriptionController.dispose();
    super.dispose();
  }

  void _save() {
    if (_descriptionController.text.trim().isEmpty) return;
    Navigator.pop(
      context,
      Incident(
        timestamp: DateTime.now(),
        category: IncidentCategory.technical,
        severity: _severity,
        location: 'Skład ${widget.trainNumber}',
        description: _descriptionController.text.trim(),
        isRollingStockFault: true,
        trainModelGroup: widget.modelGroup,
        trainNumber: widget.trainNumber,
        affectedCars: _selectedCars.toList(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Nowa usterka'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _descriptionController,
              decoration: const InputDecoration(labelText: 'Opis usterki', counterText: ''),
              maxLines: 3,
              maxLength: 300,
              autofocus: true,
            ),
            const SizedBox(height: 12),
            SegmentedButton<IncidentSeverity>(
              segments: IncidentSeverity.values
                  .map((s) => ButtonSegment(value: s, label: Text(s.label)))
                  .toList(),
              selected: {_severity},
              onSelectionChanged: (selection) => setState(() => _severity = selection.first),
            ),
            if (widget.cars.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text('Wagony (opcjonalnie)', style: TextStyle(fontSize: 12, color: Colors.grey)),
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: widget.cars
                    .map((c) => FilterChip(
                          label: Text(c),
                          selected: _selectedCars.contains(c),
                          onSelected: (v) => setState(() => v ? _selectedCars.add(c) : _selectedCars.remove(c)),
                        ))
                    .toList(),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
        FilledButton(onPressed: _save, child: const Text('Zgłoś')),
      ],
    );
  }
}

class _ResolutionEntryDialog extends StatefulWidget {
  final Incident fault;

  const _ResolutionEntryDialog({required this.fault});

  @override
  State<_ResolutionEntryDialog> createState() => _ResolutionEntryDialogState();
}

class _ResolutionEntryDialogState extends State<_ResolutionEntryDialog> {
  final _noteController = TextEditingController();

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  void _save() {
    Navigator.pop(
      context,
      Incident(
        timestamp: DateTime.now(),
        category: widget.fault.category,
        severity: widget.fault.severity,
        location: widget.fault.location,
        description: _noteController.text.trim().isEmpty ? 'Usterka usunięta' : _noteController.text.trim(),
        isRollingStockFault: true,
        trainModelGroup: widget.fault.trainModelGroup,
        trainNumber: widget.fault.trainNumber,
        isResolution: true,
        resolvesIncidentId: widget.fault.firestoreId,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Usterka usunięta'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Potwierdzasz usunięcie usterki: "${widget.fault.description}"',
            style: const TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _noteController,
            decoration: const InputDecoration(
              labelText: 'Uwagi (opcjonalnie)',
              hintText: 'np. co zrobiono',
              counterText: '',
            ),
            maxLines: 2,
            maxLength: 300,
            autofocus: true,
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
        FilledButton(onPressed: _save, child: const Text('Potwierdź usunięcie')),
      ],
    );
  }
}
