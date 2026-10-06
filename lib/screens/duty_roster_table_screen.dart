import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/crew_roster.dart';
import '../models/roster_automation_settings.dart';
import '../models/train_number_change.dart';
import '../providers/auth_provider.dart';
import '../services/crew_roster_sync_service.dart';
import '../utils/crew_roster_merge.dart';
import '../utils/roster_codes.dart';

/// Szybka, tabelkowa edycja obiegu i pociągu całej płachty naraz — zamiast
/// osobnego okienka na każdą drużynę (patrz [DutyRosterScreen._editObiegAndTrain]).
/// Tab przechodzi do kolejnego pola (domyślne zachowanie Fluttera dla pól
/// tekstowych w kolejności deklaracji), Enter zatwierdza wpisany wiersz i
/// przechodzi dalej, przycisk "Zapisz" wysyła całość naraz.
class DutyRosterTableScreen extends StatefulWidget {
  final String line;
  final String date;
  final List<CrewTeam> initialTeams;

  /// Migawka płachty z chwili otwarcia ekranu — tylko awaryjny punkt
  /// odniesienia dla wykrywania zmian numerów pociągów, gdyby przy zapisie
  /// nie dało się odczytać aktualnego dokumentu (patrz [_saveAll], który
  /// zawsze najpierw pobiera świeży stan z serwera). Może być null
  /// defensywnie (płachta jeszcze się nie wczytała).
  final CrewRoster? roster;
  final RosterAutomationSettings? automation;

  const DutyRosterTableScreen({
    super.key,
    required this.line,
    required this.date,
    required this.initialTeams,
    this.roster,
    this.automation,
  });

  @override
  State<DutyRosterTableScreen> createState() => _DutyRosterTableScreenState();
}

class _DutyRosterTableScreenState extends State<DutyRosterTableScreen> {
  final _sync = CrewRosterSyncService();
  late final List<CrewTeam> _teams;
  final List<TextEditingController> _obiegControllers = [];
  final List<TextEditingController> _trainControllers = [];
  final List<FocusNode> _obiegFocus = [];
  final List<FocusNode> _trainFocus = [];
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _teams = List<CrewTeam>.from(widget.initialTeams)
      ..sort((a, b) => compareTeamIds(a.id, b.id));
    for (final t in _teams) {
      final code = t.obiegAndTrain;
      final obieg = code.length >= 2 ? code.substring(0, 2) : code;
      final train = code.length > 2 ? code.substring(2) : '';
      _obiegControllers.add(TextEditingController(text: obieg));
      _trainControllers.add(TextEditingController(text: train));
      _obiegFocus.add(FocusNode());
      _trainFocus.add(FocusNode());
    }
  }

  @override
  void dispose() {
    for (final c in _obiegControllers) {
      c.dispose();
    }
    for (final c in _trainControllers) {
      c.dispose();
    }
    for (final f in _obiegFocus) {
      f.dispose();
    }
    for (final f in _trainFocus) {
      f.dispose();
    }
    super.dispose();
  }

  void _focusObieg(int index) {
    if (index < 0 || index >= _obiegFocus.length) return;
    _obiegFocus[index].requestFocus();
  }

  void _focusTrain(int index) => _trainFocus[index].requestFocus();

  /// Dopełnianie zerami i placeholder `XX` dla pustego obiegu przy wpisanym
  /// pociągu — patrz [combineObiegTrain] (wspólne z resztą aplikacji).
  String _combine(int index) =>
      combineObiegTrain(_obiegControllers[index].text, _trainControllers[index].text);

  void _confirmRow(int index) => setState(
    () =>
        _teams[index] = _teams[index].copyWith(obiegAndTrain: _combine(index)),
  );

  /// Wypełnia obieg tym drużynom, które jeszcze nie mają nic wpisanego —
  /// wg tych samych reguł co przy generowaniu brakujących drużyn (patrz
  /// [autoFillObiegForTeam]), bez ruszania już wypełnionych pól. Łańcuch
  /// zamian w okresie wakacyjnym liczy się od wczorajszego obiegu tej samej
  /// drużyny, więc najpierw doczytuje wczorajszą płachtę tej linii — a gdy
  /// się nie da (brak sieci/uprawnień albo płachty w ogóle nie ma), drużyny
  /// 1–13 zostają puste i instruktor dostaje o tym komunikat: obieg policzony
  /// po cichu od numeru drużyny wyglądałby jak poprawny, a byłby zgadywany.
  Future<void> _autoFillEmpty() async {
    final automation = widget.automation;
    if (automation == null) return;
    final date = DateTime.tryParse(widget.date);
    if (date == null) return;
    Map<String, int>? previousObiegByTeam = {};
    String? skippedWhy;
    if (automation.wakacyjny) {
      final prevDateKey = DateFormat(
        'yyyy-MM-dd',
      ).format(date.subtract(const Duration(days: 1)));
      try {
        final prevRoster = await _sync.get(
          line: widget.line,
          date: prevDateKey,
        );
        if (prevRoster == null) {
          previousObiegByTeam = null;
          skippedWhy = 'Brak wczorajszej płachty ($prevDateKey)';
        } else {
          previousObiegByTeam = {
            for (final t in prevRoster.teams)
              if (t.obiegAndTrain.length >= 2)
                if (int.tryParse(t.obiegAndTrain.substring(0, 2)) != null)
                  t.id: int.parse(t.obiegAndTrain.substring(0, 2)),
          };
        }
      } catch (e) {
        previousObiegByTeam = null;
        skippedWhy = 'Nie udało się pobrać wczorajszej płachty ($e)';
      }
    }
    if (!mounted) return;
    setState(() {
      for (var i = 0; i < _teams.length; i++) {
        if (_obiegControllers[i].text.trim().isNotEmpty) continue;
        final obieg = autoFillObiegForTeam(
          settings: automation,
          line: widget.line,
          teamId: _teams[i].id,
          date: date,
          previousObiegByTeam: previousObiegByTeam,
        );
        if (obieg != null) _obiegControllers[i].text = obieg;
      }
    });
    if (skippedWhy != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '$skippedWhy — obiegi drużyn 1–13 (łańcuch wakacyjny) nie zostały '
            'uzupełnione, wpisz je ręcznie.',
          ),
        ),
      );
    }
  }

  /// Czyści (bez zapisu) obieg i pociąg wszystkich drużyn w tabelce — po
  /// potwierdzeniu, żeby przypadkowy dotyk nie skasował już wypełnionej
  /// płachty. Nic nie zmienia się na serwerze, dopóki nie klikniesz "Zapisz".
  Future<void> _confirmClearTable() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Wyczyścić całą tabelę?'),
        content: Text(
          'Obieg i pociąg wszystkich drużyn na linii ${widget.line} znikną z formularza. '
          'Dopóki nie klikniesz "Zapisz", nic nie zostanie zmienione na serwerze.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Anuluj'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Wyczyść'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() {
      for (var i = 0; i < _teams.length; i++) {
        _obiegControllers[i].clear();
        _trainControllers[i].clear();
      }
    });
  }

  /// Jedno okno z osobnym, wymaganym polem powodu dla każdej zmienionej
  /// drużyny naraz — zamiast serii kolejnych modali. Zwraca null, gdy
  /// anulowano (wtedy zapis w ogóle nie następuje).
  Future<Map<String, String>?> _promptBulkTrainChangeReasons(
    List<({String teamId, String oldTrain, String newTrain})> changes,
  ) async {
    final controllers = {
      for (final c in changes) c.teamId: TextEditingController(),
    };
    var showErrors = false;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Powody zmian numerów pociągów'),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Płachta jest zatwierdzona — każda zmiana numeru pociągu wymaga powodu.',
                  ),
                  const SizedBox(height: 12),
                  for (final c in changes) ...[
                    Text(
                      'Drużyna ${c.teamId}: ${c.oldTrain} → ${c.newTrain}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    TextField(
                      controller: controllers[c.teamId],
                      maxLength: 300,
                      decoration: InputDecoration(
                        labelText: 'Powód',
                        counterText: '',
                        errorText:
                            showErrors &&
                                controllers[c.teamId]!.text.trim().isEmpty
                            ? 'Wymagane'
                            : null,
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Anuluj'),
            ),
            FilledButton(
              onPressed: () {
                final allFilled = controllers.values.every(
                  (c) => c.text.trim().isNotEmpty,
                );
                if (!allFilled) {
                  setDialogState(() => showErrors = true);
                  return;
                }
                Navigator.pop(context, true);
              },
              child: const Text('Zapisz z powodami'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return null;
    return {
      for (final entry in controllers.entries)
        entry.key: entry.value.text.trim(),
    };
  }

  Future<void> _saveAll() async {
    setState(() => _saving = true);
    for (var i = 0; i < _teams.length; i++) {
      final code = _combine(i);
      _teams[i] = _teams[i].copyWith(obiegAndTrain: code);
      // Pola pokazują to, co faktycznie idzie na serwer (dopełnione zera,
      // placeholder XX przy samym pociągu) — instruktor widzi, co zapisał.
      _obiegControllers[i].text = obiegPart(code);
      _trainControllers[i].text = trainPart(code);
    }

    // Punktem odniesienia jest AKTUALNY dokument z serwera, nie migawka z
    // chwili otwarcia ekranu — w międzyczasie inny instruktor mógł
    // zatwierdzić płachtę, zmienić obsadę zmian albo dopisać wpisy do
    // historii; zapis zbudowany na migawce po cichu by to wszystko skasował.
    // Migawka (widget.roster) zostaje tylko jako awaryjny punkt odniesienia
    // dla wykrywania zmian numerów, gdyby dokument zniknął z serwera.
    CrewRoster? current;
    try {
      current = await _sync.get(line: widget.line, date: widget.date);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Nie udało się pobrać aktualnej płachty — nie zapisano: $e')),
      );
      setState(() => _saving = false);
      return;
    }
    final roster = current ?? widget.roster;
    var newLogEntries = const <TrainNumberChangeLogEntry>[];
    if (roster != null && roster.approved) {
      final changes = <({String teamId, String oldTrain, String newTrain})>[];
      for (final team in _teams) {
        final original = roster.teams.firstWhere(
          (t) => t.id == team.id,
          orElse: () => CrewTeam(id: team.id),
        );
        final oldTrain = trainPart(original.obiegAndTrain);
        final newTrain = trainPart(team.obiegAndTrain);
        if (oldTrain.isNotEmpty && oldTrain != newTrain) {
          changes.add((
            teamId: team.id,
            oldTrain: oldTrain,
            newTrain: newTrain,
          ));
        }
      }
      if (changes.isNotEmpty) {
        final reasons = await _promptBulkTrainChangeReasons(changes);
        if (reasons == null) {
          if (mounted) setState(() => _saving = false);
          return;
        }
        if (!mounted) return;
        final appUser = context.read<AuthProvider>().appUser;
        newLogEntries = [
          for (final c in changes)
            TrainNumberChangeLogEntry(
              teamId: c.teamId,
              oldTrain: c.oldTrain,
              newTrain: c.newTrain,
              reason: reasons[c.teamId] ?? '',
              changedByUid: appUser?.uid ?? '',
              changedByName: appUser?.displayName ?? '',
              changedAt: DateTime.now(),
            ),
        ];
      }
    }

    try {
      // Tabelka edytuje tylko obieg+pociąg, więc nakładamy wyłącznie to pole
      // na aktualne drużyny zamiast podmieniać całą listę (patrz
      // applyObiegEdits) — obsada wpisana równolegle przez kogoś innego
      // przeżywa ten zapis.
      await _sync.save(
        applyObiegEdits(
          current: current,
          line: widget.line,
          date: widget.date,
          edited: _teams,
          newLogEntries: newLogEntries,
        ),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Zapisano płachtę')));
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
    return Scaffold(
      appBar: AppBar(
        title: Text('${widget.line} — szybka edycja obiegów'),
        actions: [
          IconButton(
            icon: const Icon(Icons.clear_all),
            tooltip: 'Wyczyść tabelę',
            onPressed: _saving ? null : _confirmClearTable,
          ),
          if (widget.automation != null)
            IconButton(
              icon: const Icon(Icons.auto_fix_high),
              tooltip: 'Uzupełnij puste wg reguł',
              onPressed: _autoFillEmpty,
            ),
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
            onPressed: _saving ? null : _saveAll,
          ),
        ],
      ),
      body: Column(
        children: [
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text(
              'Tab — kolejne pole. Enter — zatwierdź wiersz i przejdź dalej. '
              'Zapisz na końcu, żeby wysłać całość.',
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.separated(
              itemCount: _teams.length,
              separatorBuilder: (context, index) => const Divider(height: 1),
              itemBuilder: (context, index) => _buildRow(index),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _saving ? null : _saveAll,
        icon: const Icon(Icons.save),
        label: const Text('Zapisz'),
      ),
    );
  }

  Widget _buildRow(int index) {
    final team = _teams[index];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          SizedBox(
            width: 90,
            child: Text(
              team.id,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 70,
            child: TextField(
              controller: _obiegControllers[index],
              focusNode: _obiegFocus[index],
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              textInputAction: TextInputAction.next,
              maxLength: 2,
              decoration: const InputDecoration(
                labelText: 'Obieg',
                counterText: '',
                isDense: true,
              ),
              onSubmitted: (_) {
                _obiegControllers[index].text = padObieg(
                  _obiegControllers[index].text.trim(),
                );
                _focusTrain(index);
              },
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 90,
            child: TextField(
              controller: _trainControllers[index],
              focusNode: _trainFocus[index],
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              textInputAction: TextInputAction.done,
              maxLength: 3,
              decoration: const InputDecoration(
                labelText: 'Pociąg',
                counterText: '',
                isDense: true,
              ),
              onSubmitted: (_) {
                _trainControllers[index].text = padTrain(
                  _trainControllers[index].text.trim(),
                );
                _confirmRow(index);
                _focusObieg(index + 1);
              },
            ),
          ),
        ],
      ),
    );
  }
}
