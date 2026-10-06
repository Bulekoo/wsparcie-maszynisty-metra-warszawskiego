import 'package:flutter/material.dart';

import '../models/team_shift_hours.dart';
import '../services/team_shift_hours_service.dart';

final _hhmm = RegExp(r'^([01]?\d|2[0-3]):([0-5]\d)$');

int? _parseHHmm(String text) {
  final match = _hhmm.firstMatch(text.trim());
  if (match == null) return null;
  return int.parse(match.group(1)!) * 60 + int.parse(match.group(2)!);
}

String _formatHHmm(int? minutes) {
  if (minutes == null) return '';
  final h = (minutes ~/ 60) % 24;
  final m = minutes % 60;
  return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
}

/// Panel administratora do edycji godzin pracy drużyn 1-36 (patrz
/// [TeamShiftHoursSettings]) — steruje widocznością banera zmiany na
/// ekranie głównym (patrz shift_visibility.dart) i przypomnieniami przed
/// rozpoczęciem służby (patrz ShiftReminderScheduler). Formularz jest
/// wstępnie wypełniony prawdziwym, aktualnie obowiązującym rozkładem
/// ([TeamShiftHoursSettings.defaults]) — ten ekran to "na wszelki wypadek"
/// możliwość poprawki, nie punkt startowy od zera.
class AdminTeamShiftHoursScreen extends StatefulWidget {
  const AdminTeamShiftHoursScreen({super.key});

  @override
  State<AdminTeamShiftHoursScreen> createState() =>
      _AdminTeamShiftHoursScreenState();
}

class _AdminTeamShiftHoursScreenState
    extends State<AdminTeamShiftHoursScreen> {
  static const _teamCount = 36;

  final _service = TeamShiftHoursService();
  bool _loading = true;
  bool _saving = false;

  // key = "$team|$shiftNumber|start" albo "...|end"
  final Map<String, TextEditingController> _controllers = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  String _startKey(int team, int shift) => '$team|$shift|start';
  String _endKey(int team, int shift) => '$team|$shift|end';

  Future<void> _load() async {
    final settings = await _service.get();
    if (!mounted) return;
    setState(() {
      for (var team = 1; team <= _teamCount; team++) {
        final hours = settings.forTeamNumber(team);
        for (var shift = 1; shift <= 3; shift++) {
          final window = hours?.forShift(shift);
          _controllers[_startKey(team, shift)] = TextEditingController(
            text: _formatHHmm(window?.startMinutes),
          );
          _controllers[_endKey(team, shift)] = TextEditingController(
            text: _formatHHmm(window?.endMinutes),
          );
        }
      }
      _loading = false;
    });
  }

  Future<void> _save() async {
    final byTeam = <int, TeamShiftHours>{};
    for (var team = 1; team <= _teamCount; team++) {
      ShiftWindow? shift1;
      ShiftWindow? shift2;
      ShiftWindow? shift3;
      for (var shift = 1; shift <= 3; shift++) {
        final startText = _controllers[_startKey(team, shift)]!.text.trim();
        final endText = _controllers[_endKey(team, shift)]!.text.trim();
        if (startText.isEmpty && endText.isEmpty) continue;
        final start = _parseHHmm(startText);
        final end = _parseHHmm(endText);
        if (start == null || end == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Nieprawidłowa godzina w drużynie $team, zmiana $shift '
                '(format HH:mm, oba pola albo żadne)',
              ),
            ),
          );
          return;
        }
        final window = ShiftWindow(startMinutes: start, endMinutes: end);
        switch (shift) {
          case 1:
            shift1 = window;
          case 2:
            shift2 = window;
          default:
            shift3 = window;
        }
      }
      // Drużyna z pustymi polami też trafia do dokumentu (jako pusta mapa)
      // — to jawne wyłączenie jej okna. Pominięcie jej w dokumencie
      // oznaczałoby "brak wpisu", a odczyt uzupełnia braki domyślnymi
      // godzinami (patrz TeamShiftHoursSettings.fromMap), więc wyczyszczone
      // pola wracały przy każdym wejściu.
      byTeam[team] = TeamShiftHours(
        shift1: shift1,
        shift2: shift2,
        shift3: shift3,
      );
    }

    setState(() => _saving = true);
    try {
      await _service.save(TeamShiftHoursSettings(byTeam: byTeam));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Zapisano godziny pracy drużyn')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Błąd zapisu: $e')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: const Text('Godziny pracy drużyn')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Godziny pracy drużyn'),
        actions: [
          IconButton(
            icon: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.save),
            tooltip: 'Zapisz',
            onPressed: _saving ? null : _save,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Text(
            'Godziny startu/końca każdej zmiany, wspólne dla obu linii. Format '
            'HH:mm. Zostaw obie godziny zmiany puste, jeśli dana drużyna jej '
            'nie ma (np. drużyna 25 nie ma zmiany III). Puste godziny dla '
            'CAŁEJ drużyny wyłączają dla niej okno czasowe banera zmiany i '
            'przypomnienia przed służbą — będą działać po staremu.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          for (var team = 1; team <= _teamCount; team++) _buildTeamCard(team),
        ],
      ),
    );
  }

  Widget _buildTeamCard(int team) {
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(
              width: 40,
              child: Text(
                '$team',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            for (var shift = 1; shift <= 3; shift++)
              Expanded(child: _buildShiftCell(team, shift)),
          ],
        ),
      ),
    );
  }

  Widget _buildShiftCell(int team, int shift) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Zmiana $shift',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.labelSmall,
          ),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _controllers[_startKey(team, shift)],
                  textAlign: TextAlign.center,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: 'HH:mm',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 2),
                child: Text('–'),
              ),
              Expanded(
                child: TextField(
                  controller: _controllers[_endKey(team, shift)],
                  textAlign: TextAlign.center,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: 'HH:mm',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
