import 'package:flutter/material.dart';

import '../data/repositories/schedule_repository.dart';
import '../models/metro_line.dart';
import '../models/roster_automation_settings.dart';
import '../services/roster_automation_settings_service.dart';

/// Panel administratora do edycji reguł automatycznego przydziału obiegów
/// (patrz [RosterAutomationSettings]) — zamiast na sztywno w kodzie, teraz
/// administrator ustawia to sam, zgodnie z aktualnie obowiązującym
/// rozkładem (np. włącza/wyłącza okres wakacyjny i poprawia tabelki zamian,
/// gdy rozkład się zmieni).
class RosterAutomationSettingsScreen extends StatefulWidget {
  const RosterAutomationSettingsScreen({super.key});

  @override
  State<RosterAutomationSettingsScreen> createState() => _RosterAutomationSettingsScreenState();
}

class _RosterAutomationSettingsScreenState extends State<RosterAutomationSettingsScreen> {
  final _service = RosterAutomationSettingsService();
  final _scheduleRepo = ScheduleRepository();

  bool _loading = true;
  bool _saving = false;
  bool _wakacyjny = false;
  List<String> _lines = ['M1', 'M2'];

  // key = "$line|${group.name}|$team"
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

  String _key(String line, RosterWeekdayGroup group, int team) => '$line|${group.name}|$team';

  Future<void> _load() async {
    List<MetroLine> lines = const [];
    try {
      lines = await _scheduleRepo.getLines();
    } catch (_) {
      // Brak dostępu/sieci — zostaje fallback M1/M2.
    }
    final settings = await _service.get();
    if (!mounted) return;
    setState(() {
      if (lines.isNotEmpty) _lines = lines.map((l) => l.name).toList();
      _wakacyjny = settings.wakacyjny;
      for (final line in _lines) {
        for (final group in RosterWeekdayGroup.values) {
          final rules = settings.rulesFor(line, group);
          for (var team = 1; team <= 13; team++) {
            _controllers[_key(line, group, team)] =
                TextEditingController(text: rules[team]?.toString() ?? '');
          }
        }
      }
      _loading = false;
    });
  }

  /// Czyści (bez zapisu) wszystkie pola zamian dla aktualnie otwartej
  /// zakładki linii — po potwierdzeniu, żeby przypadkowy dotyk nie skasował
  /// jeszcze niezapisanej pracy.
  Future<void> _confirmClearTable(BuildContext context) async {
    final line = _lines[DefaultTabController.of(context).index];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Wyczyścić tabelę $line?'),
        content: const Text(
          'Wszystkie wpisane zamiany obiegów dla tej linii znikną z formularza. '
          'Dopóki nie klikniesz "Zapisz", nic nie zostanie zmienione na serwerze.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Anuluj')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Wyczyść'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() {
      for (final group in RosterWeekdayGroup.values) {
        for (var team = 1; team <= 13; team++) {
          _controllers[_key(line, group, team)]?.clear();
        }
      }
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final swapRules = <String, Map<RosterWeekdayGroup, Map<int, int>>>{};
    for (final line in _lines) {
      final byGroup = <RosterWeekdayGroup, Map<int, int>>{};
      for (final group in RosterWeekdayGroup.values) {
        final teamMap = <int, int>{};
        for (var team = 1; team <= 13; team++) {
          final text = _controllers[_key(line, group, team)]?.text.trim() ?? '';
          final value = int.tryParse(text);
          if (value != null) teamMap[team] = value;
        }
        byGroup[group] = teamMap;
      }
      swapRules[line] = byGroup;
    }
    try {
      await _service.save(RosterAutomationSettings(wakacyjny: _wakacyjny, swapRules: swapRules));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Zapisano reguły przydziału obiegów')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Błąd zapisu: $e')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: const Text('Automatyczny przydział obiegów')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    return DefaultTabController(
      length: _lines.length,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Automatyczny przydział obiegów'),
          bottom: TabBar(tabs: _lines.map((l) => Tab(text: l)).toList()),
          actions: [
            Builder(
              builder: (context) => IconButton(
                icon: const Icon(Icons.clear_all),
                tooltip: 'Wyczyść tabelę',
                onPressed: _saving ? null : () => _confirmClearTable(context),
              ),
            ),
            IconButton(
              icon: _saving
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.save),
              tooltip: 'Zapisz',
              onPressed: _saving ? null : _save,
            ),
          ],
        ),
        body: Column(
          children: [
            SwitchListTile(
              title: const Text('Okres wakacyjny'),
              subtitle: const Text(
                'Gdy włączony: obieg drużyn 1-13 z dnia poprzedniego jest przeliczany wg '
                'tabelek poniżej (klucz to wczorajszy obieg, nie stały numer drużyny)',
              ),
              value: _wakacyjny,
              onChanged: (v) => setState(() => _wakacyjny = v),
            ),
            const Divider(height: 1),
            Expanded(
              child: TabBarView(
                children: _lines.map((line) => _buildLineTab(line)).toList(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLineTab(String line) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Text(
          'Dotyczy tylko obiegów 1-13, tylko gdy okres wakacyjny jest włączony. Pole "Wczoraj N" '
          'to obieg z dnia poprzedniego (nie numer drużyny) — wpisz, na jaki obieg ma się zmienić '
          'danego dnia tygodnia. Puste pole = na płachcie pojawi się "XX" (obieg do ręcznego '
          'uzupełnienia przez instruktora), nie wczorajszy obieg.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        for (final group in RosterWeekdayGroup.values) _buildGroupCard(line, group),
      ],
    );
  }

  Widget _buildGroupCard(String line, RosterWeekdayGroup group) {
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(group.label, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                for (var team = 1; team <= 13; team++)
                  SizedBox(
                    width: 100,
                    child: TextField(
                      controller: _controllers[_key(line, group, team)],
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: 'Wczoraj $team',
                        isDense: true,
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
