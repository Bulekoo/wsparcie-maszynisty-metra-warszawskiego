import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../data/repositories/schedule_repository.dart';
import '../models/crew_roster.dart';
import '../models/metro_line.dart';
import '../models/relief_roster.dart';
import '../models/user_role.dart';
import '../providers/auth_provider.dart';
import '../providers/directory_provider.dart';
import '../services/crew_roster_sync_service.dart';
import '../services/relief_roster_sync_service.dart';

/// "Płachty" — dzienny podział drużyn (obieg/pociąg + maszyniści na 3 zmiany)
/// i stacji dla maszynistów manewrowych robiących przerwy innym. Zastępuje
/// papierowe płachty strukturalną, współdzieloną tabelą w Firestore: czyta
/// każdy zatwierdzony użytkownik, edytuje instruktor/administrator.
class DutyRosterScreen extends StatefulWidget {
  const DutyRosterScreen({super.key});

  @override
  State<DutyRosterScreen> createState() => _DutyRosterScreenState();
}

class _DutyRosterScreenState extends State<DutyRosterScreen> {
  final _scheduleRepo = ScheduleRepository();
  final _crewSync = CrewRosterSyncService();
  final _reliefSync = ReliefRosterSyncService();

  List<MetroLine> _lines = [];
  int? _lineId;
  String? _lineName;
  DateTime _date = DateTime.now();
  bool _wakacyjny = false;

  StreamSubscription<CrewRoster?>? _crewSub;
  StreamSubscription<ReliefRoster?>? _reliefSub;
  CrewRoster? _crewRoster;
  ReliefRoster? _reliefRoster;

  @override
  void initState() {
    super.initState();
    _loadLines();
  }

  @override
  void dispose() {
    _crewSub?.cancel();
    _reliefSub?.cancel();
    super.dispose();
  }

  bool get _canEdit {
    final role = context.read<AuthProvider>().appUser?.role;
    return role == UserRole.instruktor || role == UserRole.administrator;
  }

  String get _dateKey => DateFormat('yyyy-MM-dd').format(_date);

  Future<void> _loadLines() async {
    final lines = await _scheduleRepo.getLines();
    if (!mounted) return;
    setState(() => _lines = lines);
    if (lines.isNotEmpty) _selectLine(lines.first);
  }

  void _selectLine(MetroLine line) {
    setState(() {
      _lineId = line.id;
      _lineName = line.name;
      _crewRoster = null;
      _reliefRoster = null;
    });
    _resubscribe();
  }

  void _resubscribe() {
    final lineName = _lineName;
    if (lineName == null) return;
    _crewSub?.cancel();
    _crewSub = _crewSync.watch(line: lineName, date: _dateKey).listen((r) {
      if (!mounted) return;
      setState(() => _crewRoster = r);
    });
    _reliefSub?.cancel();
    _reliefSub = _reliefSync.watch(line: lineName, date: _dateKey).listen((r) {
      if (!mounted) return;
      setState(() => _reliefRoster = r);
    });
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime.now().subtract(const Duration(days: 14)),
      lastDate: DateTime.now().add(const Duration(days: 14)),
    );
    if (picked == null) return;
    setState(() {
      _date = picked;
      _crewRoster = null;
      _reliefRoster = null;
    });
    _resubscribe();
  }

  Future<void> _saveCrew(List<CrewTeam> teams) async {
    final lineName = _lineName;
    if (lineName == null) return;
    await _crewSync.save(CrewRoster(line: lineName, date: _dateKey, teams: teams));
  }

  Future<void> _saveRelief(List<ReliefStation> stations) async {
    final lineName = _lineName;
    if (lineName == null) return;
    await _reliefSync.save(ReliefRoster(line: lineName, date: _dateKey, stations: stations));
  }

  /// Dopisuje brakujące standardowe drużyny (I..XIII, D14..D25, S26.. wg
  /// [_wakacyjny]) do dzisiejszej płachty, nie ruszając już wypełnionych.
  Future<void> _generateMissingTeams() async {
    final existingIds = (_crewRoster?.teams ?? []).map((t) => t.id).toSet();
    final missing = defaultTeamIds(wakacyjny: _wakacyjny).where((id) => !existingIds.contains(id));
    final teams = List<CrewTeam>.from(_crewRoster?.teams ?? [])
      ..addAll(missing.map((id) => CrewTeam(id: id)));
    await _saveCrew(teams);
  }

  Future<void> _updateTeam(CrewTeam updated) async {
    final teams = List<CrewTeam>.from(_crewRoster?.teams ?? []);
    final index = teams.indexWhere((t) => t.id == updated.id);
    if (index != -1) {
      teams[index] = updated;
    } else {
      teams.add(updated);
    }
    await _saveCrew(teams);
  }

  Future<void> _deleteTeam(CrewTeam team) async {
    final teams = List<CrewTeam>.from(_crewRoster?.teams ?? [])..removeWhere((t) => t.id == team.id);
    await _saveCrew(teams);
  }

  Future<void> _editObiegAndTrain(CrewTeam team) async {
    final controller = TextEditingController(text: team.obiegAndTrain);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Obieg i pociąg — drużyna ${team.id}'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            labelText: 'Kod',
            helperText: 'np. 01082 = obieg 01, pociąg 082',
          ),
          autofocus: true,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Zapisz'),
          ),
        ],
      ),
    );
    if (value == null) return;
    await _updateTeam(team.copyWith(obiegAndTrain: value));
  }

  Future<void> _editShift(CrewTeam team, int shiftNumber) async {
    final current = switch (shiftNumber) {
      1 => team.shift1,
      2 => team.shift2,
      _ => team.shift3,
    };
    final result = await showDialog<ShiftAssignment>(
      context: context,
      builder: (context) => _ShiftDialog(shiftNumber: shiftNumber, existing: current),
    );
    if (result == null) return;
    final updated = switch (shiftNumber) {
      1 => team.copyWith(shift1: result),
      2 => team.copyWith(shift2: result),
      _ => team.copyWith(shift3: result),
    };
    await _updateTeam(updated);
  }

  Future<void> _editStationName({ReliefStation? existing}) async {
    final controller = TextEditingController(text: existing?.name ?? '');
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(existing == null ? 'Nowa stacja' : 'Zmień nazwę stacji'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(labelText: 'Nazwa stacji'),
          autofocus: true,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Zapisz'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    final stations = List<ReliefStation>.from(_reliefRoster?.stations ?? []);
    if (existing != null) {
      final index = stations.indexWhere((s) => s.name == existing.name);
      if (index != -1) stations[index] = ReliefStation(name: name, entries: existing.entries);
    } else {
      stations.add(ReliefStation(name: name, entries: []));
    }
    await _saveRelief(stations);
  }

  Future<void> _deleteStation(ReliefStation station) async {
    final stations = List<ReliefStation>.from(_reliefRoster?.stations ?? [])
      ..removeWhere((s) => s.name == station.name);
    await _saveRelief(stations);
  }

  Future<void> _editReliefEntry(ReliefStation station, {ReliefEntry? existing}) async {
    final result = await showDialog<ReliefEntry>(
      context: context,
      builder: (context) => _ReliefEntryDialog(existing: existing),
    );
    if (result == null) return;
    final stations = List<ReliefStation>.from(_reliefRoster?.stations ?? []);
    final stationIndex = stations.indexWhere((s) => s.name == station.name);
    if (stationIndex == -1) return;
    final entries = List<ReliefEntry>.from(stations[stationIndex].entries);
    final entryIndex = existing == null ? -1 : entries.indexOf(existing);
    if (entryIndex != -1) {
      entries[entryIndex] = result;
    } else {
      entries.add(result);
    }
    stations[stationIndex] = ReliefStation(name: station.name, entries: entries);
    await _saveRelief(stations);
  }

  Future<void> _deleteReliefEntry(ReliefStation station, ReliefEntry entry) async {
    final stations = List<ReliefStation>.from(_reliefRoster?.stations ?? []);
    final stationIndex = stations.indexWhere((s) => s.name == station.name);
    if (stationIndex == -1) return;
    final entries = List<ReliefEntry>.from(stations[stationIndex].entries)..remove(entry);
    stations[stationIndex] = ReliefStation(name: station.name, entries: entries);
    await _saveRelief(stations);
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Płachty'),
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Drużyny'),
              Tab(text: 'Stacje manewrowe'),
            ],
          ),
        ),
        body: Column(
          children: [
            _buildLineAndDatePicker(),
            const Divider(height: 1),
            Expanded(
              child: TabBarView(
                children: [
                  _buildCrewTab(),
                  _buildReliefTab(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLineAndDatePicker() {
    if (_lines.isEmpty) return const LinearProgressIndicator();
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          Expanded(
            child: Wrap(
              spacing: 8,
              children: _lines.map((line) {
                final selected = line.id == _lineId;
                return ChoiceChip(
                  label: Text(line.name),
                  selected: selected,
                  onSelected: (_) => _selectLine(line),
                );
              }).toList(),
            ),
          ),
          TextButton.icon(
            onPressed: _pickDate,
            icon: const Icon(Icons.calendar_today, size: 18),
            label: Text(DateFormat('dd.MM.yyyy').format(_date)),
          ),
        ],
      ),
    );
  }

  Widget _buildCrewTab() {
    final teams = List<CrewTeam>.from(_crewRoster?.teams ?? [])
      ..sort((a, b) => compareTeamIds(a.id, b.id));
    return Scaffold(
      body: Column(
        children: [
          if (_canEdit)
            SwitchListTile(
              dense: true,
              title: const Text('Okres wakacyjny'),
              subtitle: const Text('Mniej składów szczytowych — numeracja S kończy się na S31 zamiast S36'),
              value: _wakacyjny,
              onChanged: (v) => setState(() => _wakacyjny = v),
            ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                SizedBox(width: 64, child: Text('Drużyna', style: TextStyle(fontSize: 11, color: Colors.grey))),
                Expanded(child: Text('Zmiana I', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: Colors.grey))),
                Expanded(child: Text('Zmiana II', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: Colors.grey))),
                Expanded(child: Text('Zmiana III', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: Colors.grey))),
              ],
            ),
          ),
          Expanded(
            child: teams.isEmpty
                ? Center(
                    child: _canEdit
                        ? FilledButton.icon(
                            onPressed: _generateMissingTeams,
                            icon: const Icon(Icons.playlist_add),
                            label: const Text('Wygeneruj listę drużyn'),
                          )
                        : const Text('Brak drużyn na ten dzień'),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: teams.length,
                    itemBuilder: (context, index) => _buildTeamCard(teams[index]),
                  ),
          ),
        ],
      ),
      floatingActionButton: _canEdit && teams.isNotEmpty
          ? FloatingActionButton.extended(
              onPressed: _generateMissingTeams,
              icon: const Icon(Icons.playlist_add),
              label: const Text('Uzupełnij brakujące'),
            )
          : null,
    );
  }

  Widget _buildTeamCard(CrewTeam team) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Column(
          children: [
            Row(
              children: [
                SizedBox(
                  width: 64,
                  child: Text(
                    'Drużyna\n${team.id}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                ),
                _shiftCell(team.shift1.machinistName, team.shift1.machinistEvidenceNumber, team.shift1.machinistDriverNumber, () => _editShift(team, 1)),
                _shiftCell(team.shift2.machinistName, team.shift2.machinistEvidenceNumber, team.shift2.machinistDriverNumber, () => _editShift(team, 2)),
                _shiftCell(team.shift3.machinistName, team.shift3.machinistEvidenceNumber, team.shift3.machinistDriverNumber, () => _editShift(team, 3)),
              ],
            ),
            const Divider(height: 16),
            Row(
              children: [
                SizedBox(
                  width: 64,
                  child: InkWell(
                    onTap: _canEdit ? () => _editObiegAndTrain(team) : null,
                    child: Text(
                      team.obiegAndTrain.isEmpty ? '—' : team.obiegAndTrain,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.grey, fontSize: 12),
                    ),
                  ),
                ),
                _shiftCell(team.shift1.traineeName, team.shift1.traineeEvidenceNumber, team.shift1.traineeDriverNumber, () => _editShift(team, 1), muted: true),
                _shiftCell(team.shift2.traineeName, team.shift2.traineeEvidenceNumber, team.shift2.traineeDriverNumber, () => _editShift(team, 2), muted: true),
                _shiftCell(team.shift3.traineeName, team.shift3.traineeEvidenceNumber, team.shift3.traineeDriverNumber, () => _editShift(team, 3), muted: true),
              ],
            ),
            if (_canEdit)
              Align(
                alignment: Alignment.centerRight,
                child: IconButton(
                  icon: const Icon(Icons.delete_outline, size: 18),
                  onPressed: () => _deleteTeam(team),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _shiftCell(
    String text,
    String evidenceNumber,
    String driverNumber,
    VoidCallback onTap, {
    bool muted = false,
  }) {
    final numberLabel = driverNumber.isNotEmpty ? '$evidenceNumber ($driverNumber)' : evidenceNumber;
    return Expanded(
      child: InkWell(
        onTap: _canEdit ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                text.isEmpty ? '—' : text,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: text.isEmpty || muted ? Colors.grey : null,
                ),
                overflow: TextOverflow.ellipsis,
              ),
              if (text.isNotEmpty && numberLabel.isNotEmpty)
                Text(
                  numberLabel,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 11, color: Colors.grey),
                  overflow: TextOverflow.ellipsis,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildReliefTab() {
    final stations = _reliefRoster?.stations ?? [];
    return Scaffold(
      body: stations.isEmpty
          ? const Center(child: Text('Brak stacji na ten dzień'))
          : ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: stations.length,
              itemBuilder: (context, index) {
                final station = stations[index];
                return Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: ExpansionTile(
                    title: Text(station.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                    trailing: _canEdit
                        ? Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: const Icon(Icons.edit, size: 20),
                                onPressed: () => _editStationName(existing: station),
                              ),
                              IconButton(
                                icon: const Icon(Icons.delete_outline, size: 20),
                                onPressed: () => _deleteStation(station),
                              ),
                            ],
                          )
                        : null,
                    children: [
                      for (final entry in station.entries)
                        ListTile(
                          title: Text(entry.name),
                          subtitle: Text(
                            [
                              if (entry.evidenceNumber.isNotEmpty) entry.evidenceNumber,
                              if (entry.note.isNotEmpty) entry.note,
                            ].join(' · '),
                          ),
                          onTap: _canEdit
                              ? () => _editReliefEntry(station, existing: entry)
                              : null,
                          trailing: _canEdit
                              ? IconButton(
                                  icon: const Icon(Icons.close, size: 18),
                                  onPressed: () => _deleteReliefEntry(station, entry),
                                )
                              : null,
                        ),
                      if (_canEdit)
                        ListTile(
                          leading: const Icon(Icons.add),
                          title: const Text('Dodaj maszynistę'),
                          onTap: () => _editReliefEntry(station),
                        ),
                    ],
                  ),
                );
              },
            ),
      floatingActionButton: _canEdit
          ? FloatingActionButton.extended(
              onPressed: () => _editStationName(),
              icon: const Icon(Icons.add),
              label: const Text('Dodaj stację'),
            )
          : null,
    );
  }
}

class _ShiftDialog extends StatefulWidget {
  final int shiftNumber;
  final ShiftAssignment existing;

  const _ShiftDialog({required this.shiftNumber, required this.existing});

  @override
  State<_ShiftDialog> createState() => _ShiftDialogState();
}

class _ShiftDialogState extends State<_ShiftDialog> {
  late final TextEditingController _machinistName;
  late final TextEditingController _machinistEvidence;
  late final TextEditingController _traineeName;
  late final TextEditingController _traineeEvidence;

  // Numer maszynisty nie ma własnego pola w formularzu — podstawia się po
  // cichu razem z imieniem i nazwiskiem, gdy numer służbowy pasuje do spisu
  // telefonów, i jest tylko wyświetlany na karcie drużyny.
  late String _machinistDriverNumber;
  late String _traineeDriverNumber;

  @override
  void initState() {
    super.initState();
    _machinistName = TextEditingController(text: widget.existing.machinistName);
    _machinistEvidence = TextEditingController(text: widget.existing.machinistEvidenceNumber);
    _traineeName = TextEditingController(text: widget.existing.traineeName);
    _traineeEvidence = TextEditingController(text: widget.existing.traineeEvidenceNumber);
    _machinistDriverNumber = widget.existing.machinistDriverNumber;
    _traineeDriverNumber = widget.existing.traineeDriverNumber;
    _machinistEvidence.addListener(
      () => _autofill(_machinistEvidence, _machinistName, (n) => _machinistDriverNumber = n),
    );
    _traineeEvidence.addListener(
      () => _autofill(_traineeEvidence, _traineeName, (n) => _traineeDriverNumber = n),
    );
    _ensureDirectoryLoaded();
  }

  Future<void> _ensureDirectoryLoaded() async {
    final directory = context.read<DirectoryProvider>();
    if (directory.contacts.isEmpty) await directory.loadContacts();
  }

  /// Po wpisaniu numeru służbowego/ewidencyjnego podstawia imię, nazwisko i
  /// numer maszynisty ze spisu telefonów, żeby nie trzeba było wpisywać ich
  /// ręcznie.
  void _autofill(
    TextEditingController evidenceController,
    TextEditingController nameController,
    void Function(String driverNumber) setDriverNumber,
  ) {
    final contact = context.read<DirectoryProvider>().findByEvidenceNumber(evidenceController.text);
    if (contact != null) {
      nameController.text = contact.fullName;
      setDriverNumber(contact.driverNumber ?? '');
    }
  }

  @override
  void dispose() {
    _machinistName.dispose();
    _machinistEvidence.dispose();
    _traineeName.dispose();
    _traineeEvidence.dispose();
    super.dispose();
  }

  void _save() {
    Navigator.pop(
      context,
      ShiftAssignment(
        machinistName: _machinistName.text.trim(),
        machinistEvidenceNumber: _machinistEvidence.text.trim(),
        machinistDriverNumber: _machinistDriverNumber,
        traineeName: _traineeName.text.trim(),
        traineeEvidenceNumber: _traineeEvidence.text.trim(),
        traineeDriverNumber: _traineeDriverNumber,
      ),
    );
  }

  String get _romanShift => switch (widget.shiftNumber) {
        1 => 'I',
        2 => 'II',
        _ => 'III',
      };

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Zmiana $_romanShift'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Maszynista', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12)),
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: _machinistName,
                    decoration: const InputDecoration(labelText: 'Imię i nazwisko'),
                    autofocus: true,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _machinistEvidence,
                    decoration: const InputDecoration(labelText: 'Nr ewid.'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            const Text('Kursant (opcjonalnie)', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12)),
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: _traineeName,
                    decoration: const InputDecoration(labelText: 'Imię i nazwisko'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _traineeEvidence,
                    decoration: const InputDecoration(labelText: 'Nr ewid.'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
        FilledButton(onPressed: _save, child: const Text('Zapisz')),
      ],
    );
  }
}

class _ReliefEntryDialog extends StatefulWidget {
  final ReliefEntry? existing;

  const _ReliefEntryDialog({this.existing});

  @override
  State<_ReliefEntryDialog> createState() => _ReliefEntryDialogState();
}

class _ReliefEntryDialogState extends State<_ReliefEntryDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _evidenceController;
  late final TextEditingController _noteController;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _nameController = TextEditingController(text: e?.name ?? '');
    _evidenceController = TextEditingController(text: e?.evidenceNumber ?? '');
    _noteController = TextEditingController(text: e?.note ?? '');
  }

  @override
  void dispose() {
    _nameController.dispose();
    _evidenceController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  void _save() {
    if (_nameController.text.trim().isEmpty) return;
    Navigator.pop(
      context,
      ReliefEntry(
        name: _nameController.text.trim(),
        evidenceNumber: _evidenceController.text.trim(),
        note: _noteController.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? 'Nowy maszynista' : 'Edytuj wpis'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _nameController,
            decoration: const InputDecoration(labelText: 'Imię i nazwisko'),
            autofocus: true,
          ),
          TextField(
            controller: _evidenceController,
            decoration: const InputDecoration(labelText: 'Nr ewidencyjny'),
          ),
          TextField(
            controller: _noteController,
            decoration: const InputDecoration(labelText: 'Uwagi (np. godziny)'),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
        FilledButton(onPressed: _save, child: const Text('Zapisz')),
      ],
    );
  }
}
