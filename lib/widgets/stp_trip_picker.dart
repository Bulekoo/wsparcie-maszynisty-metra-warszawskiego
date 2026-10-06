import 'package:flutter/material.dart';

import '../models/crew_roster.dart';
import '../models/relief_roster.dart';
import '../services/crew_roster_sync_service.dart';
import '../services/relief_roster_sync_service.dart';

/// Osoba wybrana jako "wyjeżdżająca na STP" — z numerem ewidencyjnym, żeby
/// dało się ją powiązać z realnym kontem (patrz home_screen.dart._endShift),
/// a nie tylko zapisać jako wolny tekst.
class StpCandidate {
  final String name;
  final String evidenceNumber;

  const StpCandidate({required this.name, required this.evidenceNumber});

  // Tożsamość to numer ewidencyjny — ale osoba dopisana ręcznie bez numeru
  // (bo instruktor go nie pamięta) musi być rozróżnialna po nazwisku,
  // inaczej każda kolejna taka osoba "jest równa" pierwszej i po cichu nie
  // trafia ani na listę, ani do raportu.
  @override
  bool operator ==(Object other) =>
      other is StpCandidate &&
      other.evidenceNumber == evidenceNumber &&
      (evidenceNumber.isNotEmpty || other.name == name);

  @override
  int get hashCode => evidenceNumber.isNotEmpty ? evidenceNumber.hashCode : Object.hash('', name);
}

/// Pokazuje wybór osób, które danego dnia wyjeżdżały na STP, na podstawie
/// płachty (drużyny + stacje manewrowe) dla podanej linii i dnia. Zwraca
/// null, gdy instruktor pominie krok.
Future<List<StpCandidate>?> showStpTripPicker(
  BuildContext context, {
  required String lineName,
  required String date,
}) {
  return showDialog<List<StpCandidate>>(
    context: context,
    builder: (_) => _StpTripPickerDialog(lineName: lineName, date: date),
  );
}

class _StpTripPickerDialog extends StatefulWidget {
  final String lineName;
  final String date;

  const _StpTripPickerDialog({required this.lineName, required this.date});

  @override
  State<_StpTripPickerDialog> createState() => _StpTripPickerDialogState();
}

class _StpTripPickerDialogState extends State<_StpTripPickerDialog> {
  final _crewSync = CrewRosterSyncService();
  final _reliefSync = ReliefRosterSyncService();
  final _manualNameController = TextEditingController();
  final _manualEvidenceController = TextEditingController();

  bool _loading = true;
  List<StpCandidate> _candidates = [];
  final Set<StpCandidate> _selected = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final candidates = <StpCandidate>{};
    try {
      final crew = await _crewSync.get(line: widget.lineName, date: widget.date);
      for (final team in crew?.teams ?? const <CrewTeam>[]) {
        for (final shift in [team.shift1, team.shift2, team.shift3]) {
          if (shift.machinistEvidenceNumber.isNotEmpty) {
            candidates.add(
              StpCandidate(name: shift.machinistName, evidenceNumber: shift.machinistEvidenceNumber),
            );
          }
          if (shift.traineeEvidenceNumber.isNotEmpty) {
            candidates.add(
              StpCandidate(name: shift.traineeName, evidenceNumber: shift.traineeEvidenceNumber),
            );
          }
        }
      }
      final relief = await _reliefSync.get(line: widget.lineName, date: widget.date);
      for (final station in relief?.stations ?? const <ReliefStation>[]) {
        for (final entry in station.entries) {
          if (entry.evidenceNumber.isNotEmpty) {
            candidates.add(StpCandidate(name: entry.name, evidenceNumber: entry.evidenceNumber));
          }
        }
      }
    } catch (_) {
      // Brak sieci/dostępu — lista zostanie pusta, można dodać ręcznie.
    }
    if (!mounted) return;
    setState(() {
      _candidates = candidates.toList()..sort((a, b) => a.name.compareTo(b.name));
      _loading = false;
    });
  }

  void _addManual() {
    final name = _manualNameController.text.trim();
    if (name.isEmpty) return;
    final candidate = StpCandidate(name: name, evidenceNumber: _manualEvidenceController.text.trim());
    setState(() {
      if (!_candidates.contains(candidate)) _candidates.add(candidate);
      _selected.add(candidate);
      _manualNameController.clear();
      _manualEvidenceController.clear();
    });
  }

  @override
  void dispose() {
    _manualNameController.dispose();
    _manualEvidenceController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Kto wyjeżdżał na STP?'),
      content: SizedBox(
        width: 360,
        child: _loading
            ? const SizedBox(height: 120, child: Center(child: CircularProgressIndicator()))
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_candidates.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text('Brak osób na dzisiejszej płachcie tej linii — dodaj ręcznie poniżej.'),
                    )
                  else
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 260),
                      child: SingleChildScrollView(
                        child: Column(
                          children: _candidates.map((c) {
                            return CheckboxListTile(
                              dense: true,
                              title: Text(c.name.isEmpty ? c.evidenceNumber : c.name),
                              subtitle: c.evidenceNumber.isNotEmpty ? Text('Nr ew. ${c.evidenceNumber}') : null,
                              value: _selected.contains(c),
                              onChanged: (v) => setState(() {
                                if (v == true) {
                                  _selected.add(c);
                                } else {
                                  _selected.remove(c);
                                }
                              }),
                            );
                          }).toList(),
                        ),
                      ),
                    ),
                  const Divider(),
                  const Text(
                    'Kogoś brakuje na liście?',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: _manualNameController,
                          decoration: const InputDecoration(labelText: 'Imię i nazwisko'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _manualEvidenceController,
                          decoration: const InputDecoration(labelText: 'Nr ewid.'),
                        ),
                      ),
                      IconButton(icon: const Icon(Icons.add), onPressed: _addManual),
                    ],
                  ),
                ],
              ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Pomiń')),
        FilledButton(
          onPressed: () => Navigator.pop(context, _selected.toList()),
          child: const Text('Zapisz'),
        ),
      ],
    );
  }
}
