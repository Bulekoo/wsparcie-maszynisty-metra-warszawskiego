import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/repositories/schedule_repository.dart';
import '../models/capability.dart';
import '../models/contact.dart';
import '../models/crew_roster.dart';
import '../models/machinist_authorization.dart';
import '../models/metro_line.dart';
import '../models/relief_roster.dart';
import '../models/roster_automation_settings.dart';
import '../models/roster_strike.dart';
import '../models/train_number_change.dart';
import '../providers/auth_provider.dart';
import '../providers/directory_provider.dart';
import '../services/admin_service.dart';
import '../services/auth_service.dart';
import '../services/crew_roster_sync_service.dart';
import '../services/relief_roster_sync_service.dart';
import '../services/roster_automation_settings_service.dart';
import '../utils/crew_roster_merge.dart';
import '../utils/evidence_autofill.dart';
import '../utils/roster_codes.dart';
import '../utils/station_direction.dart';
import 'duty_roster_table_screen.dart';
import 'roster_photo_import_screen.dart';

/// Wybór skrótu adnotacji przy skreśleniu kogoś z płachty (patrz
/// [RosterStrike]) — chipy z [commonRosterStrikeCodes] jednym dotknięciem
/// albo dowolny własny tekst. Współdzielone między płachtą drużyn i stacji.
Future<String?> _pickStrikeCode(BuildContext context) async {
  final controller = TextEditingController();
  final result = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Powód skreślenia'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            children: commonRosterStrikeCodes
                .map(
                  (c) => ActionChip(
                    label: Text(c),
                    onPressed: () => Navigator.pop(context, c),
                  ),
                )
                .toList(),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: controller,
            decoration: const InputDecoration(labelText: 'Inny skrót'),
            autofocus: true,
            onSubmitted: (v) {
              final trimmed = v.trim();
              if (trimmed.isNotEmpty) Navigator.pop(context, trimmed);
            },
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Anuluj'),
        ),
        FilledButton(
          onPressed: () {
            final trimmed = controller.text.trim();
            if (trimmed.isNotEmpty) Navigator.pop(context, trimmed);
          },
          child: const Text('Zapisz'),
        ),
      ],
    ),
  );
  controller.dispose();
  return result;
}

/// Wynik zwracany z [_ReliefEntryDialog] zamiast zwykłego [ReliefEntry], gdy
/// instruktor wybrał "Skreśl i zastąp" — [_editReliefEntry] oznacza wtedy
/// ISTNIEJĄCY wpis jako skreślony (zamiast go nadpisywać) i od razu otwiera
/// dodawanie zastępstwa na tej samej stacji/zmianie.
class _StrikeRequest {
  final String code;
  _StrikeRequest(this.code);
}

/// "Płachty" — dzienny podział drużyn (obieg/pociąg + maszyniści na 3 zmiany)
/// i stacji dla maszynistów manewrowych robiących przerwy innym. Zastępuje
/// papierowe płachty strukturalną, współdzieloną tabelą w Firestore: czyta
/// każdy zatwierdzony użytkownik, edytuje ten, kto ma uprawnienie
/// [Capability.editDutyRoster] (np. Mistrz Płacht).
class DutyRosterScreen extends StatefulWidget {
  const DutyRosterScreen({super.key});

  @override
  State<DutyRosterScreen> createState() => _DutyRosterScreenState();
}

class _DutyRosterScreenState extends State<DutyRosterScreen> {
  final _scheduleRepo = ScheduleRepository();
  final _crewSync = CrewRosterSyncService();
  final _reliefSync = ReliefRosterSyncService();
  final _adminService = AdminService();
  final _rosterAutomationService = RosterAutomationSettingsService();

  List<MetroLine> _lines = [];
  int? _lineId;
  String? _lineName;
  DateTime _date = DateTime.now();
  bool _wakacyjny = false;

  /// Błąd wczytania linii (patrz [_loadLines]) — bez tego pola nie dało się
  /// odróżnić "jeszcze się ładuje" od "nigdy się nie załaduje", więc
  /// niezłapany wyjątek (np. lokalna baza w złym stanie) zostawiał ekran na
  /// wieczystym spinnerze zamiast pokazać, że coś poszło nie tak.
  String? _linesError;

  /// Czy dzielić płachtę na kilka wąskich kolumn obok siebie (patrz
  /// [_columnsForWidth]), czy trzymać ją jako jedną, czytelną kolumnę
  /// wyciągniętą na całą szerokość — osobista preferencja wyświetlania,
  /// zapamiętywana lokalnie na tym urządzeniu (patrz
  /// [_loadSplitColumnsPref]).
  bool _splitColumns = true;
  static const _splitColumnsPrefKey = 'duty_roster_split_columns';

  /// Reguły automatycznego przydziału obiegów (patrz
  /// [RosterAutomationSettings]) — wczytane raz przy starcie ekranu;
  /// [_wakacyjny] startuje z wartości stąd, ale instruktor może ją dla tej
  /// sesji nadpisać przełącznikiem "Okres wakacyjny".
  RosterAutomationSettings _rosterAutomation =
      RosterAutomationSettings.defaults;

  /// [_rosterAutomation] z podmienioną flagą [wakacyjny] na aktualny stan
  /// przełącznika na tym ekranie — instruktor przełącza go tu na bieżąco (a
  /// nie w panelu administratora), więc to ON JEST rozstrzygający dla
  /// automatyzacji, nie wartość wczytana raz przy starcie ekranu.
  RosterAutomationSettings get _effectiveAutomation =>
      _rosterAutomation.copyWith(wakacyjny: _wakacyjny);

  StreamSubscription<CrewRoster?>? _crewSub;
  StreamSubscription<ReliefRoster?>? _reliefSub;
  CrewRoster? _crewRoster;
  ReliefRoster? _reliefRoster;

  // Do kolorowania płachty: pomarańczowe tło dla nazwiska maszynisty z ważną
  // autoryzacją na serię 81, jasnoniebieski tekst dla kursantów (patrz
  // _crewSheetShiftCell). Kluczowane numerem ewidencyjnym, bo tyle ma wpis
  // w płachcie — nie ma tam uid.
  Map<String, AppUser> _usersByServiceNumber = {};

  @override
  void initState() {
    super.initState();
    _loadLines();
    _loadUsers();
    _loadRosterAutomation();
    _loadSplitColumnsPref();
  }

  Future<void> _loadSplitColumnsPref() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => _splitColumns = prefs.getBool(_splitColumnsPrefKey) ?? true);
  }

  Future<void> _toggleSplitColumns() async {
    setState(() => _splitColumns = !_splitColumns);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_splitColumnsPrefKey, _splitColumns);
  }

  Future<void> _loadRosterAutomation() async {
    try {
      final settings = await _rosterAutomationService.get();
      if (!mounted) return;
      setState(() {
        _rosterAutomation = settings;
        _wakacyjny = settings.wakacyjny;
      });
    } catch (_) {
      // Brak dostępu/sieci — zostają wartości domyślne, przełącznik nadal
      // działa ręcznie.
    }
  }

  Future<void> _loadUsers() async {
    try {
      final users = await _adminService.listUsers();
      if (!mounted) return;
      setState(() {
        _usersByServiceNumber = {
          for (final u in users)
            if (u.serviceNumber.isNotEmpty) u.serviceNumber: u,
        };
      });
    } catch (_) {
      // Brak dostępu/sieci — płachta po prostu wyświetli się bez kolorowania.
    }
  }

  @override
  void dispose() {
    _crewSub?.cancel();
    _reliefSub?.cancel();
    super.dispose();
  }

  // Jedno uprawnienie na całą edycję płachty — także na wejście do edycji
  // tabelarycznej (DutyRosterTableScreen) i importu ze zdjęcia
  // (RosterPhotoImportScreen), które otwierają się wyłącznie stąd.
  bool get _canEdit =>
      context.read<AuthProvider>().appUser?.can(Capability.editDutyRoster) ?? false;

  String get _dateKey => DateFormat('yyyy-MM-dd').format(_date);

  Future<void> _loadLines() async {
    setState(() => _linesError = null);
    try {
      final lines = await _scheduleRepo.getLines();
      if (!mounted) return;
      setState(() => _lines = lines);
      if (lines.isNotEmpty) _selectLine(lines.first);
    } catch (e) {
      if (!mounted) return;
      setState(() => _linesError = 'Nie udało się wczytać linii: $e');
    }
  }

  void _selectLine(MetroLine line) {
    setState(() {
      _lineId = line.id;
      _lineName = line.name;
      _crewRoster = null;
      _reliefRoster = null;
      _maxDate = _today;
    });
    _resubscribe();
    _loadDateBounds(line.name);
  }

  static DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  // Widoczność płachty: od wczoraj, przez dziś, do najdalszego dnia w
  // przyszłości, dla którego ktoś już dodał płachtę (drużyny albo stacje
  // manewrowe) — nie da się przeglądać dowolnie odległej przyszłości ani
  // starszej historii niż wczoraj.
  DateTime? _maxDate;

  Future<void> _loadDateBounds(String line) async {
    try {
      final crewDates = await _crewSync.getExistingDates(line: line);
      final reliefDates = await _reliefSync.getExistingDates(line: line);
      final parsed = {...crewDates, ...reliefDates}
          .map((d) => DateTime.tryParse(d))
          .whereType<DateTime>()
          .where((d) => !d.isBefore(_today))
          .toList();
      if (!mounted || _lineName != line) return;
      setState(() {
        _maxDate = parsed.isEmpty
            ? _today
            : parsed.reduce((a, b) => a.isAfter(b) ? a : b);
      });
    } catch (_) {
      if (mounted && _lineName == line) setState(() => _maxDate = _today);
    }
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

  // Maszynista (bez prawa edycji) widzi maksymalnie 5 dni: wczoraj, dziś i do
  // 3 kolejnych dni w przyszłości, o ile dla nich w ogóle jest już płachta.
  // Edytujący płachty mogą przygotowywać je z wyprzedzeniem —
  // ograniczenie do "najdalszej już istniejącej daty" uniemożliwiałoby
  // utworzenie pierwszej przyszłej płachty (nie ma jeszcze czego
  // rozszerzać), więc dla nich to zawsze co najmniej miesiąc do przodu.
  DateTime get _effectiveMaxDate {
    final realMax = _maxDate ?? _today;
    if (_canEdit) {
      final editableCap = _today.add(const Duration(days: 30));
      return realMax.isAfter(editableCap) ? realMax : editableCap;
    }
    final cap = _today.add(const Duration(days: 3));
    return realMax.isBefore(cap) ? realMax : cap;
  }

  bool get _canGoPrevDay {
    final minDate = _today.subtract(const Duration(days: 1));
    final normalizedDate = DateTime(_date.year, _date.month, _date.day);
    return normalizedDate.isAfter(minDate);
  }

  bool get _canGoNextDay {
    final normalizedDate = DateTime(_date.year, _date.month, _date.day);
    return normalizedDate.isBefore(_effectiveMaxDate);
  }

  /// Krok o jeden dzień strzałką — te same granice co w [_pickDate] (od
  /// wczoraj do [_effectiveMaxDate]), żeby maszynista nie mógł strzałką
  /// wyjść poza dni, które i tak są dla niego zablokowane w kalendarzu.
  void _stepDay(int deltaDays) {
    final next = DateTime(_date.year, _date.month, _date.day + deltaDays);
    final minDate = _today.subtract(const Duration(days: 1));
    if (next.isBefore(minDate) || next.isAfter(_effectiveMaxDate)) return;
    setState(() {
      _date = next;
      _crewRoster = null;
      _reliefRoster = null;
    });
    _resubscribe();
  }

  Future<void> _pickDate() async {
    final minDate = _today.subtract(const Duration(days: 1));
    final maxDate = _effectiveMaxDate;
    final normalizedDate = DateTime(_date.year, _date.month, _date.day);
    final initialDate = normalizedDate.isBefore(minDate)
        ? minDate
        : (normalizedDate.isAfter(maxDate) ? maxDate : normalizedDate);
    final picked = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: minDate,
      lastDate: maxDate,
    );
    if (picked == null) return;
    setState(() {
      _date = picked;
      _crewRoster = null;
      _reliefRoster = null;
    });
    _resubscribe();
  }

  /// Zawsze buduje zapis na bazie aktualnie wczytanej płachty (przez
  /// [CrewRoster.copyWith]), a nie od zera — inaczej każdy zapis cicho
  /// zdejmowałby zatwierdzenie i kasował historię zmian numerów pociągów.
  Future<void> _saveCrew(List<CrewTeam> teams) async {
    final lineName = _lineName;
    if (lineName == null) return;
    final base =
        _crewRoster ?? CrewRoster(line: lineName, date: _dateKey, teams: teams);
    await _crewSync.save(base.copyWith(teams: teams));
  }

  Future<void> _approveCrewRoster(BuildContext context) async {
    final roster = _crewRoster;
    if (roster == null || roster.approved) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Zatwierdzić płachtę?'),
        content: Text(
          '${roster.line}, $_dateKey — po zatwierdzeniu każda zmiana numeru pociągu w drużynie '
          'będzie wymagała podania powodu.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Anuluj'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Zatwierdź'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!context.mounted) return;
    final appUser = context.read<AuthProvider>().appUser;
    await _crewSync.save(
      roster.copyWith(
        approved: true,
        approvedByUid: appUser?.uid ?? '',
        approvedByName: appUser?.displayName ?? '',
        approvedAt: DateTime.now(),
      ),
    );
  }

  /// Prosi o powód zmiany numeru pociągu na zatwierdzonej płachcie — null,
  /// gdy anulowano (zapis wtedy w ogóle nie następuje).
  Future<String?> _promptTrainChangeReason({
    required String teamId,
    required String oldTrain,
    required String newTrain,
  }) async {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text('Powód zmiany pociągu — drużyna $teamId'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Płachta jest zatwierdzona — zmiana pociągu $oldTrain → $newTrain wymaga podania powodu.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              maxLength: 300,
              decoration: const InputDecoration(
                labelText: 'Powód zmiany',
                counterText: '',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Anuluj'),
          ),
          FilledButton(
            onPressed: () {
              final reason = controller.text.trim();
              if (reason.isEmpty) return;
              Navigator.pop(context, reason);
            },
            child: const Text('Zapisz z powodem'),
          ),
        ],
      ),
    );
  }

  Future<void> _saveRelief(List<ReliefStation> stations) async {
    final lineName = _lineName;
    if (lineName == null) return;
    await _reliefSync.save(
      ReliefRoster(line: lineName, date: _dateKey, stations: stations),
    );
  }

  /// Wczorajszy obieg każdej drużyny na tej linii (pierwsze 2 cyfry
  /// [CrewTeam.obiegAndTrain], jeśli już wpisane) — łańcuch zamian w okresie
  /// wakacyjnym liczy się od tego, co drużyna faktycznie miała dzień
  /// wcześniej, a nie od jej stałego numeru (patrz [resolveObiegForTeam]).
  Future<Map<String, int>> _previousObiegByTeam(String lineName) async {
    if (!_wakacyjny) return {};
    final prevDateKey = DateFormat(
      'yyyy-MM-dd',
    ).format(_date.subtract(const Duration(days: 1)));
    try {
      final prevRoster = await _crewSync.get(line: lineName, date: prevDateKey);
      if (prevRoster == null) return {};
      final result = <String, int>{};
      for (final t in prevRoster.teams) {
        final code = t.obiegAndTrain;
        if (code.length < 2) continue;
        final value = int.tryParse(code.substring(0, 2));
        if (value != null) result[t.id] = value;
      }
      return result;
    } catch (_) {
      return {};
    }
  }

  /// Dopisuje brakujące standardowe drużyny (I..XIII, D14..D25, S26.. wg
  /// [_wakacyjny]) do dzisiejszej płachty, nie ruszając już wypełnionych.
  /// Obieg każdej nowej drużyny wypełnia się od razu wg
  /// [RosterAutomationSettings] (patrz [resolveObiegForTeam]) — sam numer,
  /// dwucyfrowy, bez pociągu (ten instruktor wpisuje ręcznie, dopisując do
  /// pola przez [_editObiegAndTrain]).
  Future<void> _generateMissingTeams() async {
    final lineName = _lineName;
    if (lineName == null) return;
    final existingIds = (_crewRoster?.teams ?? []).map((t) => t.id).toSet();
    final missing = defaultTeamIds(
      line: lineName,
      wakacyjny: _wakacyjny,
    ).where((id) => !existingIds.contains(id));
    final previousObieg = await _previousObiegByTeam(lineName);
    final teams = List<CrewTeam>.from(_crewRoster?.teams ?? [])
      ..addAll(
        missing.map((id) {
          final obieg = resolveObiegForTeam(
            settings: _effectiveAutomation,
            line: lineName,
            teamId: id,
            date: _date,
            previousObieg: previousObieg[id],
          );
          return CrewTeam(id: id, obiegAndTrain: obieg ?? '');
        }),
      );
    await _saveCrew(teams);
  }

  /// Dopisuje brakujące standardowe stacje manewrowe danej linii (patrz
  /// [defaultStationNames]), nie ruszając już istniejących.
  Future<void> _generateMissingStations() async {
    final lineName = _lineName;
    if (lineName == null) return;
    final existingNames = (_reliefRoster?.stations ?? [])
        .map((s) => s.name)
        .toSet();
    final missing = defaultStationNames(
      line: lineName,
    ).where((name) => !existingNames.contains(name));
    final stations = List<ReliefStation>.from(_reliefRoster?.stations ?? [])
      ..addAll(missing.map((name) => ReliefStation(name: name, entries: [])));
    await _saveRelief(stations);
  }

  /// Zapisuje edycję jednej drużyny jako funkcję nakładaną na jej AKTUALNY
  /// stan (patrz [applyTeamEdit]), a nie jako gotowy obiekt złapany przed
  /// otwarciem dialogu. Płachtę edytuje równolegle kilku instruktorów, a
  /// dialog z powodem zmiany pociągu potrafi być otwarty minutami — w tym
  /// czasie przychodzą snapshoty z cudzymi wpisami, które zapis całego
  /// dokumentu (set) z migawki sprzed dialogu cicho by cofnął.
  Future<void> _updateTeam(
    String teamId,
    CrewTeam Function(CrewTeam current) edit,
  ) async {
    CrewTeam? currentTeam() => _crewRoster?.teams
        .cast<CrewTeam?>()
        .firstWhere((t) => t!.id == teamId, orElse: () => null);

    String? reason;
    final before = currentTeam();
    if (_crewRoster?.approved == true && before != null) {
      final oldTrain = trainPart(before.obiegAndTrain);
      final newTrain = trainPart(edit(before).obiegAndTrain);
      if (oldTrain.isNotEmpty && oldTrain != newTrain) {
        reason = await _promptTrainChangeReason(
          teamId: teamId,
          oldTrain: oldTrain,
          newTrain: newTrain,
        );
        if (reason == null || !mounted) return;
      }
    }

    final lineName = _lineName;
    if (lineName == null) return;
    // Dopiero TERAZ (po dialogu) bierzemy płachtę i drużynę — snapshot mógł
    // ją w międzyczasie podmienić.
    final roster = _crewRoster;
    final previous = currentTeam();
    TrainNumberChangeLogEntry? logEntry;
    if (reason != null && previous != null) {
      final oldTrain = trainPart(previous.obiegAndTrain);
      final newTrain = trainPart(edit(previous).obiegAndTrain);
      if (oldTrain != newTrain) {
        final appUser = context.read<AuthProvider>().appUser;
        logEntry = TrainNumberChangeLogEntry(
          teamId: teamId,
          oldTrain: oldTrain,
          newTrain: newTrain,
          reason: reason,
          changedByUid: appUser?.uid ?? '',
          changedByName: appUser?.displayName ?? '',
          changedAt: DateTime.now(),
        );
      }
    }
    await _crewSync.save(
      applyTeamEdit(
        current: roster,
        line: lineName,
        date: _dateKey,
        teamId: teamId,
        edit: edit,
        logEntry: logEntry,
      ),
    );
  }

  Future<void> _deleteTeam(CrewTeam team) async {
    final teams = List<CrewTeam>.from(_crewRoster?.teams ?? [])
      ..removeWhere((t) => t.id == team.id);
    await _saveCrew(teams);
  }

  Future<void> _editObiegAndTrain(CrewTeam team) async {
    final controller = TextEditingController(text: team.obiegAndTrain);
    String? errorText;
    // Wpis idzie przez normalizeObiegTrainInput (dopełnienie zer, odstęp
    // między obiegiem a pociągiem), a niejednoznaczny ('1082') jest
    // odrzucany z komunikatem — wcześniej zapisywał się dosłownie i każdy
    // odczyt ciął go po 2 znakach na obieg 10 / pociąg 82.
    final value = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Obieg i pociąg — drużyna ${team.id}'),
          content: TextField(
            controller: controller,
            decoration: InputDecoration(
              labelText: 'Kod',
              helperText: 'np. 01082 = obieg 01, pociąg 082 (albo "1 82")',
              errorText: errorText,
            ),
            autofocus: true,
            onChanged: (_) {
              if (errorText != null) setDialogState(() => errorText = null);
            },
          ),
          actions: [
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
              onPressed: () async {
                Navigator.pop(context);
                await _confirmDeleteTeam(team);
              },
              child: const Text('Usuń drużynę'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Anuluj'),
            ),
            FilledButton(
              onPressed: () {
                final normalized = normalizeObiegTrainInput(controller.text);
                if (normalized == null) {
                  setDialogState(
                    () => errorText =
                        'Wpisz 2 cyfry obiegu i 3 cyfry pociągu (01082) albo rozdziel je odstępem (1 82)',
                  );
                  return;
                }
                Navigator.pop(context, normalized);
              },
              child: const Text('Zapisz'),
            ),
          ],
        ),
      ),
    );
    if (value == null) return;
    await _updateTeam(team.id, (current) => current.copyWith(obiegAndTrain: value));
  }

  Future<void> _editShift(CrewTeam team, int shiftNumber) async {
    final current = switch (shiftNumber) {
      1 => team.shift1,
      2 => team.shift2,
      _ => team.shift3,
    };
    final result = await showDialog<ShiftAssignment>(
      context: context,
      builder: (context) =>
          _ShiftDialog(shiftNumber: shiftNumber, existing: current),
    );
    if (result == null) return;
    // Tylko TA zmiana jest nakładana na aktualną drużynę — pozostałe dwie
    // mógł w międzyczasie wpisać ktoś inny (patrz [_updateTeam]).
    await _updateTeam(
      team.id,
      (current) => switch (shiftNumber) {
        1 => current.copyWith(shift1: result),
        2 => current.copyWith(shift2: result),
        _ => current.copyWith(shift3: result),
      },
    );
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
          if (existing != null)
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
              onPressed: () async {
                Navigator.pop(context);
                await _confirmDeleteStation(existing);
              },
              child: const Text('Usuń stację'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Anuluj'),
          ),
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
      if (index != -1) {
        stations[index] = ReliefStation(name: name, entries: existing.entries);
      }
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

  Future<void> _confirmDeleteStation(ReliefStation station) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Usunąć stację ${station.name}?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Anuluj'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Usuń'),
          ),
        ],
      ),
    );
    if (confirmed == true) await _deleteStation(station);
  }

  Future<void> _editReliefEntry(
    ReliefStation station, {
    ReliefEntry? existing,
    int shift = 1,
  }) async {
    final result = await showDialog<Object>(
      context: context,
      builder: (context) => _ReliefEntryDialog(
        existing: existing,
        defaultShift: shift,
        onDelete: existing == null
            ? null
            : () => _deleteReliefEntry(station, existing),
      ),
    );
    if (result == null) return;
    final stations = List<ReliefStation>.from(_reliefRoster?.stations ?? []);
    final stationIndex = stations.indexWhere((s) => s.name == station.name);
    if (stationIndex == -1) return;
    final entries = List<ReliefEntry>.from(stations[stationIndex].entries);
    // indexOf porównuje po wartości (patrz ReliefEntry.==) — lista pochodzi
    // z aktualnego snapshotu, a [existing] z tego, który był w chwili
    // otwarcia dialogu. -1 znaczy, że ktoś w międzyczasie zmienił/usunął
    // ten wpis: lepiej powiedzieć to wprost niż dopisać duplikat albo po
    // cichu nic nie zrobić.
    final entryIndex = existing == null ? -1 : entries.indexOf(existing);
    if (existing != null && entryIndex == -1) {
      _notifyRosterChangedMeanwhile();
      return;
    }

    // "Skreśl i zastąp": zostaw ISTNIEJĄCY wpis (oznaczony jako skreślony),
    // zamiast go nadpisywać, i od razu otwórz dodawanie zastępstwa na tej
    // samej stacji/zmianie.
    if (result is _StrikeRequest) {
      if (existing == null) return;
      entries[entryIndex] = existing.copyWith(
        strike: () => RosterStrike(
          name: existing.name,
          evidenceNumber: existing.evidenceNumber,
          code: result.code,
        ),
      );
      stations[stationIndex] = ReliefStation(
        name: station.name,
        entries: entries,
      );
      await _saveRelief(stations);
      if (!mounted) return;
      await _editReliefEntry(stations[stationIndex], shift: shift);
      return;
    }

    final entry = result as ReliefEntry;
    if (entryIndex != -1) {
      entries[entryIndex] = entry;
    } else {
      entries.add(entry);
    }
    stations[stationIndex] = ReliefStation(
      name: station.name,
      entries: entries,
    );
    await _saveRelief(stations);
  }

  Future<void> _deleteReliefEntry(
    ReliefStation station,
    ReliefEntry entry,
  ) async {
    final stations = List<ReliefStation>.from(_reliefRoster?.stations ?? []);
    final stationIndex = stations.indexWhere((s) => s.name == station.name);
    if (stationIndex == -1) return;
    final entries = List<ReliefEntry>.from(stations[stationIndex].entries);
    if (!entries.remove(entry)) {
      _notifyRosterChangedMeanwhile();
      return;
    }
    stations[stationIndex] = ReliefStation(
      name: station.name,
      entries: entries,
    );
    await _saveRelief(stations);
  }

  void _notifyRosterChangedMeanwhile() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Płachta zmieniła się w międzyczasie — ten wpis już tak nie wygląda, spróbuj ponownie.',
        ),
      ),
    );
  }

  /// Nadpisuje obieg (nie pociąg) każdej JUŻ ISTNIEJĄCEJ drużyny 1-13 wg
  /// reguł automatyzacji — w odróżnieniu od [_generateMissingTeams], które
  /// dotyka tylko nowo dopisywanych drużyn. Przydaje się, gdy płachta
  /// została już wygenerowana zanim reguły/przełącznik wakacyjny były
  /// poprawnie ustawione i trzeba to skorygować bez kasowania całego dnia.
  Future<void> _confirmRecomputeRotatingObiegs(BuildContext context) async {
    final lineName = _lineName;
    if (lineName == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Przeliczyć obiegi drużyn 1-13?'),
        content: const Text(
          'Obieg (nie pociąg) każdej już wpisanej drużyny 1-13 zostanie nadpisany wg '
          'aktualnych reguł automatyzacji i wczorajszej płachty. Drużyny spoza 1-13 nie '
          'zmienią się.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Anuluj'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Przelicz'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final previousObieg = await _previousObiegByTeam(lineName);
    final teams = List<CrewTeam>.from(_crewRoster?.teams ?? []);
    for (var i = 0; i < teams.length; i++) {
      final n = arabicNumberForTeamId(teams[i].id);
      if (n == null || n < 1 || n > 13) continue;
      final obieg = resolveObiegForTeam(
        settings: _effectiveAutomation,
        line: lineName,
        teamId: teams[i].id,
        date: _date,
        previousObieg: previousObieg[teams[i].id],
      );
      if (obieg == null) continue;
      final currentCode = teams[i].obiegAndTrain;
      final train = currentCode.length > 2 ? currentCode.substring(2) : '';
      teams[i] = teams[i].copyWith(obiegAndTrain: '$obieg$train');
    }
    await _saveCrew(teams);
  }

  Future<void> _openTableEdit(BuildContext context) async {
    final lineName = _lineName;
    if (lineName == null) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DutyRosterTableScreen(
          line: lineName,
          date: _dateKey,
          initialTeams: _crewRoster?.teams ?? [],
          roster: _crewRoster,
          automation: _effectiveAutomation,
        ),
      ),
    );
  }

  /// Płachta nie ma już osobnych zakładek (patrz [build]), więc zamiast
  /// zgadywać "którą część" z aktywnej zakładki, po prostu pytamy wprost.
  Future<void> _openPhotoImport(BuildContext context) async {
    final lineName = _lineName;
    if (lineName == null) return;
    final docType = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Import ze zdjęcia — którą płachtę?'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'crew'),
            child: const Text('Drużyny'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'relief'),
            child: const Text('Maszyniści manewrowi'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'combined'),
            child: const Text('Razem (jedna kartka — np. weekend, M2)'),
          ),
        ],
      ),
    );
    if (docType == null || !context.mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => RosterPhotoImportScreen(
          line: lineName,
          date: _dateKey,
          docType: docType,
        ),
      ),
    );
  }

  Future<void> _confirmClearRoster(BuildContext context) async {
    final lineName = _lineName;
    if (lineName == null) return;
    final scope = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Co usunąć?'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'crew'),
            child: const Text('Drużyny'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'relief'),
            child: const Text('Maszyniści manewrowi'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'all'),
            child: const Text('Wszystko'),
          ),
        ],
      ),
    );
    if (scope == null || !context.mounted) return;
    final label = switch (scope) {
      'crew' => 'drużyn',
      'relief' => 'maszynistów manewrowych',
      _ => 'całej płachty (drużyn i maszynistów manewrowych)',
    };
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Usunąć całą płachtę $label?'),
        content: Text('$lineName, $_dateKey — tej operacji nie da się cofnąć.'),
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
            child: const Text('Usuń wszystko'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (scope == 'crew' || scope == 'all') await _saveCrew([]);
    if (scope == 'relief' || scope == 'all') await _saveRelief([]);
  }

  @override
  Widget build(BuildContext context) {
    final teams = List<CrewTeam>.from(_crewRoster?.teams ?? [])
      ..sort((a, b) => compareTeamIds(a.id, b.id));
    final stations = List<ReliefStation>.from(_reliefRoster?.stations ?? [])
      ..sort(
        (a, b) =>
            stationCodeNumber(a.name).compareTo(stationCodeNumber(b.name)),
      );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Płachty'),
        actions: [
          IconButton(
            icon: Icon(_splitColumns ? Icons.view_week : Icons.view_agenda),
            tooltip: _splitColumns
                ? 'Płachta w kolumnach — dotknij, by pokazać jako jedną, przewijaną kolumnę'
                : 'Płachta w jednej kolumnie — dotknij, by dzielić na kolumny do ekranu',
            onPressed: _toggleSplitColumns,
          ),
          if (_canEdit)
            IconButton(
              icon: Icon(
                _crewRoster?.approved == true
                    ? Icons.verified
                    : Icons.verified_outlined,
                color: _crewRoster?.approved == true ? Colors.green : null,
              ),
              tooltip: _crewRoster?.approved == true
                  ? 'Płachta zatwierdzona przez ${_crewRoster?.approvedByName ?? '?'}'
                  : 'Zatwierdź płachtę',
              onPressed:
                  _lineName == null ||
                      _crewRoster == null ||
                      _crewRoster!.approved
                  ? null
                  : () => _approveCrewRoster(context),
            ),
          if (_canEdit)
            IconButton(
              icon: const Icon(Icons.table_rows_outlined),
              tooltip: 'Szybka edycja obiegów (tabelka)',
              onPressed: _lineName == null
                  ? null
                  : () => _openTableEdit(context),
            ),
          if (_canEdit)
            IconButton(
              icon: const Icon(Icons.sync),
              tooltip: 'Przelicz obiegi 1-13 wg reguł',
              onPressed: _lineName == null
                  ? null
                  : () => _confirmRecomputeRotatingObiegs(context),
            ),
          if (_canEdit)
            IconButton(
              icon: const Icon(Icons.document_scanner),
              tooltip: 'Importuj ze zdjęcia',
              onPressed: _lineName == null
                  ? null
                  : () => _openPhotoImport(context),
            ),
          if (_canEdit)
            IconButton(
              icon: const Icon(Icons.delete_sweep_outlined),
              tooltip: 'Usuń całą płachtę',
              onPressed: _lineName == null
                  ? null
                  : () => _confirmClearRoster(context),
            ),
        ],
      ),
      body: Column(
        children: [
          _buildLineAndDatePicker(),
          const Divider(height: 1),
          if (_canEdit)
            SwitchListTile(
              dense: true,
              title: const Text('Okres wakacyjny'),
              subtitle: const Text(
                'Mniej składów szczytowych — numeracja S kończy się na S31 zamiast S36',
              ),
              value: _wakacyjny,
              onChanged: (v) => setState(() => _wakacyjny = v),
            ),
          // Bez zakładek — jedna płachta, drużyny i maszyniści manewrowi
          // jedno pod drugim w tym samym przewijanym widoku.
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _sectionHeader('Drużyny'),
                  _buildCrewSection(teams),
                  const Divider(height: 40, thickness: 1),
                  _sectionHeader('Maszyniści manewrowi'),
                  _buildReliefSection(stations),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionHeader(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
    child: Text(
      title,
      style: Theme.of(
        context,
      ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
    ),
  );

  Widget _buildLineAndDatePicker() {
    if (_linesError != null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_linesError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _loadLines,
              icon: const Icon(Icons.refresh),
              label: const Text('Spróbuj ponownie'),
            ),
          ],
        ),
      );
    }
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
          IconButton(
            icon: const Icon(Icons.chevron_left),
            tooltip: 'Poprzedni dzień',
            onPressed: _canGoPrevDay ? () => _stepDay(-1) : null,
          ),
          TextButton.icon(
            onPressed: _pickDate,
            icon: const Icon(Icons.calendar_today, size: 18),
            label: Text(DateFormat('dd.MM.yyyy').format(_date)),
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right),
            tooltip: 'Następny dzień',
            onPressed: _canGoNextDay ? () => _stepDay(1) : null,
          ),
        ],
      ),
    );
  }

  static const _teamColWidth = 60.0;
  static const _shiftColWidth = 160.0;
  static const _headerRowHeight = 28.0;
  static const _teamRowHeight = 58.0;

  // Stacja (PM) może mieć kilku maszynistów naraz w jednej zmianie, więc
  // wiersz jest wyższy niż w płachcie drużyn (tam zawsze co najwyżej
  // maszynista + kursant).
  static const _stationRowHeight = 72.0;

  Widget _buildCrewSection(List<CrewTeam> teams) {
    if (teams.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: _canEdit
            ? FilledButton.icon(
                onPressed: _generateMissingTeams,
                icon: const Icon(Icons.playlist_add),
                label: const Text('Wygeneruj listę drużyn'),
              )
            : const Text('Brak drużyn na ten dzień'),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: _buildCrewBoard(teams),
        ),
        if (_canEdit)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: OutlinedButton.icon(
              onPressed: _generateMissingTeams,
              icon: const Icon(Icons.playlist_add),
              label: const Text('Uzupełnij brakujące drużyny'),
            ),
          ),
      ],
    );
  }

  // Płachta przewija się teraz w pionie razem z resztą strony (patrz
  // [build]), więc — w odróżnieniu od wcześniejszej wersji z osobnymi
  // zakładkami — nie ma tu żadnego skalowania FittedBox do wysokości
  // ekranu, tylko naturalny rozmiar tekstu. [_splitColumns] decyduje
  // wyłącznie o tym, czy ułożyć drużyny w kilku kolumnach obok siebie
  // (mniej przewijania w pionie na szerokim ekranie), czy w jednej
  // kolumnie wyciągniętej na całą szerokość (patrz [_columnsForWidth]).
  Widget _buildCrewBoard(List<CrewTeam> teams) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (_splitColumns) {
          final columns = _columnsForWidth(constraints.maxWidth);
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: _buildCrewSheet(teams, columns),
          );
        }
        final shiftColWidth = math.max(
          _shiftColWidth,
          (constraints.maxWidth - 16 - _teamColWidth) / 3,
        );
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: _buildCrewColumn(teams, shiftColWidth: shiftColWidth),
        );
      },
    );
  }

  static const _crewColumnGap = 20.0;

  /// Liczba kolumn (1..6) obok siebie, które zmieszczą się w dostępnej
  /// szerokości przy stałej szerokości kolumny — więcej kolumn na szerokim
  /// ekranie, mniej (albo jedna) na wąskim telefonie w pionie. Wspólne dla
  /// płachty drużyn i płachty stacji (różnią się tylko szerokością kolumny
  /// zmiany, patrz [_stationSheetShiftCell] vs. [_crewSheetShiftCell]).
  int _columnsForWidth(
    double availableWidth, {
    double shiftColWidth = _shiftColWidth,
  }) {
    final columnWidth = _teamColWidth + shiftColWidth * 3 + _crewColumnGap;
    if (columnWidth <= 0) return 1;
    return (availableWidth / columnWidth).floor().clamp(1, 6);
  }

  // Płachta podzielona na kilka kolumn obok siebie zamiast jednej długiej —
  // przy FittedBox skalującym do dostępnego miejsca wychodzi z tego
  // czytelniejszy tekst niż przy jednej wysokiej, wąskiej tabelce.
  Widget _buildCrewSheet(List<CrewTeam> teams, int columns) {
    final perColumn = (teams.length / columns).ceil();
    final chunks = <List<CrewTeam>>[];
    for (var i = 0; i < teams.length; i += perColumn) {
      chunks.add(teams.sublist(i, math.min(i + perColumn, teams.length)));
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < chunks.length; i++) ...[
          if (i > 0) const SizedBox(width: _crewColumnGap),
          _buildCrewColumn(chunks[i]),
        ],
      ],
    );
  }

  // [shiftColWidth] domyślnie to sztywna szerokość kolumny w podzielonym
  // widoku ([_splitColumns]); w widoku jednokolumnowym wywołujący przekazuje
  // szerokość wyliczoną z dostępnego miejsca, żeby płachta wypełniała cały
  // ekran zamiast zostawiać puste marginesy po bokach.
  Widget _buildCrewColumn(
    List<CrewTeam> teams, {
    double shiftColWidth = _shiftColWidth,
  }) {
    final totalWidth = _teamColWidth + shiftColWidth * 3;
    return SizedBox(
      width: totalWidth,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _crewSheetHeaderRow(shiftColWidth: shiftColWidth),
          for (final team in teams)
            _crewSheetTeamRow(team, shiftColWidth: shiftColWidth),
        ],
      ),
    );
  }

  static const _headerStyle = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.bold,
    color: Colors.grey,
  );

  Widget _crewSheetHeaderRow({double shiftColWidth = _shiftColWidth}) {
    return Container(
      height: _headerRowHeight,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: Colors.grey.shade600)),
      ),
      child: Row(
        children: [
          const SizedBox(
            width: _teamColWidth,
            child: Center(child: Text('Drużyna', style: _headerStyle)),
          ),
          SizedBox(
            width: shiftColWidth,
            child: const Center(child: Text('Zmiana I', style: _headerStyle)),
          ),
          SizedBox(
            width: shiftColWidth,
            child: const Center(child: Text('Zmiana II', style: _headerStyle)),
          ),
          SizedBox(
            width: shiftColWidth,
            child: const Center(child: Text('Zmiana III', style: _headerStyle)),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDeleteTeam(CrewTeam team) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Usunąć drużynę ${team.id}?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Anuluj'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Usuń'),
          ),
        ],
      ),
    );
    if (confirmed == true) await _deleteTeam(team);
  }

  Widget _crewSheetTeamRow(
    CrewTeam team, {
    double shiftColWidth = _shiftColWidth,
  }) {
    return Container(
      height: _teamRowHeight,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: Colors.grey.shade800)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: _teamColWidth,
            child: InkWell(
              onTap: _canEdit ? () => _editObiegAndTrain(team) : null,
              onLongPress: _canEdit ? () => _confirmDeleteTeam(team) : null,
              child: Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      isInstructorTeamId(team.id)
                          ? 'Drużyna ${team.id}'
                          : team.id,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                    if (team.obiegAndTrain.isNotEmpty)
                      Text(
                        team.obiegAndTrain,
                        style: const TextStyle(fontSize: 9, color: Colors.grey),
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
            ),
          ),
          _crewSheetShiftCell(team, 1, shiftColWidth: shiftColWidth),
          _crewSheetShiftCell(team, 2, shiftColWidth: shiftColWidth),
          _crewSheetShiftCell(team, 3, shiftColWidth: shiftColWidth),
        ],
      ),
    );
  }

  // "000" oznacza kursanta bez jeszcze nadanego numeru maszynisty — to
  // sygnał sam w sobie (patrz Contact.isTrainee), więc pokazujemy go wprost.
  static String _numberLabel(String evidenceNumber, String driverNumber) =>
      driverNumber.isNotEmpty
      ? '$evidenceNumber ($driverNumber)'
      : evidenceNumber;

  bool _hasValidAuthorization(String evidenceNumber, AuthorizationType type) {
    if (evidenceNumber.isEmpty) return false;
    final authorizations =
        _usersByServiceNumber[evidenceNumber]?.authorizations ?? const [];
    return authorizations.any((a) => a.type == type && !a.isExpired);
  }

  bool _isTraineeByEvidence(String evidenceNumber) {
    if (evidenceNumber.isEmpty) return false;
    return context
            .read<DirectoryProvider>()
            .findByEvidenceNumber(evidenceNumber)
            ?.isTrainee ??
        false;
  }

  Widget _crewSheetShiftCell(
    CrewTeam team,
    int shiftNumber, {
    double shiftColWidth = _shiftColWidth,
  }) {
    final shift = switch (shiftNumber) {
      1 => team.shift1,
      2 => team.shift2,
      _ => team.shift3,
    };
    final machinistNumber = _numberLabel(
      shift.machinistEvidenceNumber,
      shift.machinistDriverNumber,
    );
    final traineeNumber = _numberLabel(
      shift.traineeEvidenceNumber,
      shift.traineeDriverNumber,
    );
    // Pomarańczowe tło nazwiska: ważna autoryzacja na serię 81. Kursanci
    // (słot kursanta z definicji, albo maszynista bez jeszcze nadanego
    // numeru — patrz Contact.isTrainee) mają nazwisko jasnoniebieskie.
    final machinistHasSeria81 = _hasValidAuthorization(
      shift.machinistEvidenceNumber,
      AuthorizationType.seria81,
    );
    final machinistIsTrainee = _isTraineeByEvidence(
      shift.machinistEvidenceNumber,
    );

    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: machinistHasSeria81
                ? const EdgeInsets.symmetric(horizontal: 4, vertical: 1)
                : EdgeInsets.zero,
            decoration: machinistHasSeria81
                ? BoxDecoration(
                    color: Colors.orange.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(4),
                  )
                : null,
            child: Text(
              shift.machinistName.isEmpty ? '—' : shift.machinistName,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: shift.machinistName.isEmpty
                    ? Colors.grey
                    : machinistIsTrainee
                    ? Colors.lightBlueAccent
                    : null,
              ),
            ),
          ),
          if (machinistNumber.isNotEmpty)
            Text(
              machinistNumber,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 10, color: Colors.grey),
            ),
          if (shift.traineeName.isNotEmpty)
            Text(
              traineeNumber.isNotEmpty
                  ? '+ ${shift.traineeName} ($traineeNumber)'
                  : '+ ${shift.traineeName}',
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 9,
                color: Colors.lightBlueAccent,
              ),
            ),
          if (shift.machinistStrike != null)
            Text(
              '${shift.machinistStrike!.name} (${shift.machinistStrike!.code})',
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 8,
                color: Colors.grey,
                decoration: TextDecoration.lineThrough,
              ),
            ),
        ],
      ),
    );

    return SizedBox(
      width: shiftColWidth,
      child: DragTarget<_CrewDragPayload>(
        onWillAcceptWithDetails: (details) =>
            _canEdit &&
            (details.data.teamId != team.id ||
                details.data.shift != shiftNumber),
        onAcceptWithDetails: (details) => _moveCrewAssignment(
          details.data,
          toTeamId: team.id,
          toShift: shiftNumber,
        ),
        builder: (context, candidateData, rejectedData) {
          final highlighted = candidateData.isNotEmpty;
          return InkWell(
            onTap: _canEdit ? () => _editShift(team, shiftNumber) : null,
            child: Container(
              decoration: highlighted
                  ? BoxDecoration(
                      color: Colors.blueAccent.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(4),
                    )
                  : null,
              child: (_canEdit && !shift.isEmpty)
                  ? Draggable<_CrewDragPayload>(
                      data: _CrewDragPayload(
                        teamId: team.id,
                        shift: shiftNumber,
                        assignment: shift,
                      ),
                      feedback: Material(
                        color: Colors.transparent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Theme.of(
                              context,
                            ).colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: Colors.blueAccent),
                          ),
                          child: Text(
                            shift.machinistName,
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                      childWhenDragging: Opacity(opacity: 0.3, child: content),
                      child: content,
                    )
                  : content,
            ),
          );
        },
      ),
    );
  }

  /// Przenosi CAŁY przydział zmiany (maszynista + ewentualny kursant) do
  /// innej drużyny/zmiany. Jeśli miejsce docelowe było już zajęte, to
  /// zamiana — to co tam było ląduje w miejscu, skąd przeciągano (inaczej
  /// przeciąganie na zajętą komórkę bezpowrotnie by kogoś nadpisało).
  Future<void> _moveCrewAssignment(
    _CrewDragPayload payload, {
    required String toTeamId,
    required int toShift,
  }) async {
    if (payload.teamId == toTeamId && payload.shift == toShift) return;
    final teams = List<CrewTeam>.from(_crewRoster?.teams ?? []);
    final fromIndex = teams.indexWhere((t) => t.id == payload.teamId);
    final toIndex = teams.indexWhere((t) => t.id == toTeamId);
    if (fromIndex == -1 || toIndex == -1) return;

    ShiftAssignment shiftOf(CrewTeam team, int shiftNumber) =>
        switch (shiftNumber) {
          1 => team.shift1,
          2 => team.shift2,
          _ => team.shift3,
        };
    CrewTeam withShift(CrewTeam team, int shiftNumber, ShiftAssignment value) =>
        switch (shiftNumber) {
          1 => team.copyWith(shift1: value),
          2 => team.copyWith(shift2: value),
          _ => team.copyWith(shift3: value),
        };

    final displaced = shiftOf(teams[toIndex], toShift);
    teams[fromIndex] = withShift(teams[fromIndex], payload.shift, displaced);
    teams[toIndex] = withShift(teams[toIndex], toShift, payload.assignment);

    await _saveCrew(teams);
  }

  Widget _buildReliefSection(List<ReliefStation> stations) {
    if (stations.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: _canEdit
            ? FilledButton.icon(
                onPressed: _generateMissingStations,
                icon: const Icon(Icons.playlist_add),
                label: const Text('Wygeneruj listę stacji'),
              )
            : const Text('Brak stacji na ten dzień'),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: _buildReliefBoard(stations),
        ),
        if (_canEdit)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _generateMissingStations,
                  icon: const Icon(Icons.playlist_add),
                  label: const Text('Uzupełnij brakujące stacje'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _editStationName(),
                  icon: const Icon(Icons.add),
                  label: const Text('Dodaj stację'),
                ),
              ],
            ),
          ),
      ],
    );
  }

  // Ta sama zasada co przy płachcie drużyn (patrz [_buildCrewBoard]) — bez
  // FittedBox, kolumny dobierają się wyłącznie do szerokości. Jedyna różnica
  // — w komórce zmiany może być kilku maszynistów naraz, nie tylko jeden +
  // kursant.
  Widget _buildReliefBoard(List<ReliefStation> stations) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (_splitColumns) {
          final columns = _columnsForWidth(constraints.maxWidth);
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: _buildStationSheet(stations, columns),
          );
        }
        final shiftColWidth = math.max(
          _shiftColWidth,
          (constraints.maxWidth - 16 - _teamColWidth) / 3,
        );
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: _buildStationColumn(stations, shiftColWidth: shiftColWidth),
        );
      },
    );
  }

  // Ta sama zasada podziału na kolumny co _buildCrewSheet — patrz komentarz
  // tam.
  Widget _buildStationSheet(List<ReliefStation> stations, int columns) {
    final perColumn = (stations.length / columns).ceil();
    final chunks = <List<ReliefStation>>[];
    for (var i = 0; i < stations.length; i += perColumn) {
      chunks.add(stations.sublist(i, math.min(i + perColumn, stations.length)));
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < chunks.length; i++) ...[
          if (i > 0) const SizedBox(width: _crewColumnGap),
          _buildStationColumn(chunks[i]),
        ],
      ],
    );
  }

  Widget _buildStationColumn(
    List<ReliefStation> stations, {
    double shiftColWidth = _shiftColWidth,
  }) {
    final totalWidth = _teamColWidth + shiftColWidth * 3;
    return SizedBox(
      width: totalWidth,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _stationSheetHeaderRow(shiftColWidth: shiftColWidth),
          for (final station in stations)
            _stationSheetRow(station, shiftColWidth: shiftColWidth),
        ],
      ),
    );
  }

  Widget _stationSheetHeaderRow({double shiftColWidth = _shiftColWidth}) {
    return Container(
      height: _headerRowHeight,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: Colors.grey.shade600)),
      ),
      child: Row(
        children: [
          const SizedBox(
            width: _teamColWidth,
            child: Center(child: Text('Stacja', style: _headerStyle)),
          ),
          SizedBox(
            width: shiftColWidth,
            child: const Center(child: Text('Zmiana I', style: _headerStyle)),
          ),
          SizedBox(
            width: shiftColWidth,
            child: const Center(child: Text('Zmiana II', style: _headerStyle)),
          ),
          SizedBox(
            width: shiftColWidth,
            child: const Center(child: Text('Zmiana III', style: _headerStyle)),
          ),
        ],
      ),
    );
  }

  Widget _stationSheetRow(
    ReliefStation station, {
    double shiftColWidth = _shiftColWidth,
  }) {
    return Container(
      height: _stationRowHeight,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: Colors.grey.shade800)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: _teamColWidth,
            child: InkWell(
              onTap: _canEdit
                  ? () => _editStationName(existing: station)
                  : null,
              child: Center(
                child: Text(
                  station.name,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
              ),
            ),
          ),
          _stationSheetShiftCell(station, 1, shiftColWidth: shiftColWidth),
          _stationSheetShiftCell(station, 2, shiftColWidth: shiftColWidth),
          _stationSheetShiftCell(station, 3, shiftColWidth: shiftColWidth),
        ],
      ),
    );
  }

  Widget _stationSheetShiftCell(
    ReliefStation station,
    int shiftNumber, {
    double shiftColWidth = _shiftColWidth,
  }) {
    final entries = station.entries
        .where((e) => e.shift == shiftNumber)
        .toList();
    return SizedBox(
      width: shiftColWidth,
      child: DragTarget<_StationDragPayload>(
        onWillAcceptWithDetails: (details) =>
            _canEdit &&
            (details.data.stationName != station.name ||
                details.data.shift != shiftNumber),
        onAcceptWithDetails: (details) => _moveStationEntry(
          details.data,
          toStation: station.name,
          toShift: shiftNumber,
        ),
        builder: (context, candidateData, rejectedData) {
          final highlighted = candidateData.isNotEmpty;
          return InkWell(
            onTap: _canEdit
                ? () => _onTapStationShift(station, shiftNumber)
                : null,
            child: Container(
              decoration: highlighted
                  ? BoxDecoration(
                      color: Colors.blueAccent.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(4),
                    )
                  : null,
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: entries.isEmpty
                  ? const Center(
                      child: Text(
                        '—',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    )
                  : Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (final e in entries.take(3))
                          _stationEntryLabel(station, shiftNumber, e),
                        if (entries.length > 3)
                          Text(
                            '+${entries.length - 3} więcej',
                            style: const TextStyle(
                              fontSize: 9,
                              color: Colors.grey,
                            ),
                          ),
                      ],
                    ),
            ),
          );
        },
      ),
    );
  }

  // Przeciągnięcie przenosi osobę do innej stacji/zmiany (patrz
  // _moveStationEntry) — zwykłe dotknięcie bez ruchu wciąż otwiera edycję
  // (Draggable rozróżnia to samo, bez potrzeby przytrzymania: LongPress
  // wymagał odczekania w miejscu, co przy szybkim przeciągnięciu myszą albo
  // palcem w ogóle się nie uruchamiało).
  Widget _stationEntryLabel(
    ReliefStation station,
    int shiftNumber,
    ReliefEntry entry,
  ) {
    final label = entry.evidenceNumber.isNotEmpty
        ? '${entry.name} (${entry.evidenceNumber})'
        : entry.name;
    final strike = entry.strike;
    // Skreślony wpis to zapis historyczny (kto był, zanim go zastąpiono), nie
    // aktywne przypisanie — mniejsza, wyszarzona czcionka z przekreśleniem
    // i adnotacją zamiast normalnego wyglądu, i bez przeciągania.
    if (strike != null) {
      return Text(
        '${strike.name} (${strike.code})',
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontSize: 9,
          color: Colors.grey,
          decoration: TextDecoration.lineThrough,
        ),
      );
    }
    final text = Text(
      label,
      textAlign: TextAlign.center,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 11),
    );
    if (!_canEdit) return text;
    return Draggable<_StationDragPayload>(
      data: _StationDragPayload(
        stationName: station.name,
        shift: shiftNumber,
        entry: entry,
      ),
      feedback: Material(
        color: Colors.transparent,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: Colors.blueAccent),
          ),
          child: Text(label, style: const TextStyle(fontSize: 12)),
        ),
      ),
      childWhenDragging: Opacity(opacity: 0.3, child: text),
      child: text,
    );
  }

  /// Przenosi osobę do innej stacji i/albo innej zmiany (przeciągnij i
  /// upuść) — usuwa ją z dotychczasowego miejsca i dopisuje w nowym z
  /// odpowiednio zmienionym polem shift, jednym zapisem całej płachty.
  Future<void> _moveStationEntry(
    _StationDragPayload payload, {
    required String toStation,
    required int toShift,
  }) async {
    if (payload.stationName == toStation && payload.shift == toShift) return;
    final stations = List<ReliefStation>.from(_reliefRoster?.stations ?? []);

    final fromIndex = stations.indexWhere((s) => s.name == payload.stationName);
    if (fromIndex == -1) return;
    final fromEntries = List<ReliefEntry>.from(stations[fromIndex].entries)
      ..remove(payload.entry);
    stations[fromIndex] = ReliefStation(
      name: stations[fromIndex].name,
      entries: fromEntries,
    );

    final toIndex = stations.indexWhere((s) => s.name == toStation);
    if (toIndex == -1) return;
    final moved = ReliefEntry(
      name: payload.entry.name,
      evidenceNumber: payload.entry.evidenceNumber,
      note: payload.entry.note,
      shift: toShift,
    );
    final toEntries = List<ReliefEntry>.from(stations[toIndex].entries)
      ..add(moved);
    stations[toIndex] = ReliefStation(
      name: stations[toIndex].name,
      entries: toEntries,
    );

    await _saveRelief(stations);
  }

  /// Dotknięcie komórki zmiany na PM: pusta → od razu dodaj; dokładnie jedna
  /// osoba → od razu edytuj; kilka osób → najpierw wybierz kogo (albo dodaj
  /// kolejną) — tak samo mało kliknięć jak przy płachcie drużyn dla
  /// najczęstszego przypadku, bez gubienia się przy kilku osobach naraz.
  Future<void> _onTapStationShift(
    ReliefStation station,
    int shiftNumber,
  ) async {
    final entries = station.entries
        .where((e) => e.shift == shiftNumber)
        .toList();
    if (entries.isEmpty) {
      await _editReliefEntry(station, shift: shiftNumber);
      return;
    }
    // Nawet przy JEDNEJ osobie pokazujemy ten sam wybór co przy kilku
    // (edytuj / dodaj kolejną) — wcześniej jedna osoba od razu otwierała jej
    // edycję bez żadnej możliwości dodania drugiej, więc "Dodaj maszynistę"
    // było dostępne dopiero od dwóch osób w komórce.
    final chosen = await showDialog<Object>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(
          '${station.name} — Zmiana ${_romanShiftLabel(shiftNumber)}',
        ),
        children: [
          for (final e in entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, e),
              child: Text(
                e.strike != null
                    ? '${e.strike!.name} (${e.strike!.code}) — skreślony'
                    : e.evidenceNumber.isNotEmpty
                    ? '${e.name} (${e.evidenceNumber})'
                    : e.name,
              ),
            ),
          SimpleDialogOption(
            onPressed: () =>
                Navigator.pop(context, _addNewStationEntrySentinel),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.add, size: 18),
                SizedBox(width: 8),
                Text('Dodaj maszynistę'),
              ],
            ),
          ),
        ],
      ),
    );
    if (chosen == null) return;
    if (identical(chosen, _addNewStationEntrySentinel)) {
      await _editReliefEntry(station, shift: shiftNumber);
    } else {
      await _editReliefEntry(
        station,
        existing: chosen as ReliefEntry,
        shift: shiftNumber,
      );
    }
  }
}

class _CrewDragPayload {
  final String teamId;
  final int shift;
  final ShiftAssignment assignment;
  _CrewDragPayload({
    required this.teamId,
    required this.shift,
    required this.assignment,
  });
}

class _StationDragPayload {
  final String stationName;
  final int shift;
  final ReliefEntry entry;
  _StationDragPayload({
    required this.stationName,
    required this.shift,
    required this.entry,
  });
}

const _addNewStationEntrySentinel = Object();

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

  // Osobny stan autouzupełniania dla każdego z dwóch numerów ewidencyjnych
  // (patrz [EvidenceAutofill]).
  final _machinistAutofill = EvidenceAutofill();
  final _traineeAutofill = EvidenceAutofill();

  /// Poprzedni maszynista tej zmiany, skreślony (np. urlop na żądanie) —
  /// patrz [_strikeCurrentMachinist]/[RosterStrike].
  RosterStrike? _machinistStrike;

  @override
  void initState() {
    super.initState();
    _machinistName = TextEditingController(text: widget.existing.machinistName);
    _machinistEvidence = TextEditingController(
      text: widget.existing.machinistEvidenceNumber,
    );
    _traineeName = TextEditingController(text: widget.existing.traineeName);
    _traineeEvidence = TextEditingController(
      text: widget.existing.traineeEvidenceNumber,
    );
    _machinistDriverNumber = widget.existing.machinistDriverNumber;
    _traineeDriverNumber = widget.existing.traineeDriverNumber;
    _machinistStrike = widget.existing.machinistStrike;
    _machinistEvidence.addListener(
      () => _autofill(
        _machinistEvidence,
        _machinistName,
        _machinistAutofill,
        (n) => _machinistDriverNumber = n,
      ),
    );
    _traineeEvidence.addListener(
      () => _autofill(
        _traineeEvidence,
        _traineeName,
        _traineeAutofill,
        (n) => _traineeDriverNumber = n,
      ),
    );
    _ensureDirectoryLoaded();
  }

  Future<void> _ensureDirectoryLoaded() async {
    final directory = context.read<DirectoryProvider>();
    if (directory.contacts.isEmpty) await directory.loadContacts();
  }

  /// Po wpisaniu numeru służbowego/ewidencyjnego podstawia imię, nazwisko i
  /// numer maszynisty ze spisu telefonów, żeby nie trzeba było wpisywać ich
  /// ręcznie — a gdy numer przestaje pasować, cofa to podstawienie (patrz
  /// [EvidenceAutofill]): inaczej po ręcznej korekcie na kogoś spoza spisu
  /// na płachcie zostawał numer prawa kierowania poprzedniej osoby.
  void _autofill(
    TextEditingController evidenceController,
    TextEditingController nameController,
    EvidenceAutofill tracker,
    void Function(String driverNumber) setDriverNumber,
  ) {
    final contact = context.read<DirectoryProvider>().findByEvidenceNumber(
      evidenceController.text,
    );
    final step = tracker.onEvidenceChanged(
      currentName: nameController.text,
      matchedName: contact?.fullName,
      matchedDriverNumber: contact?.driverNumber,
    );
    if (step.name != null && step.name != nameController.text) {
      nameController.text = step.name!;
    }
    setDriverNumber(step.driverNumber);
  }

  @override
  void dispose() {
    _machinistName.dispose();
    _machinistEvidence.dispose();
    _traineeName.dispose();
    _traineeEvidence.dispose();
    super.dispose();
  }

  /// Pole imienia i nazwiska z podpowiedziami ze spisu telefonów w trakcie
  /// wpisywania — uzupełnienie [_autofill], które działa tylko w drugą
  /// stronę (po numerze). Wybranie podpowiedzi ustawia numer ewidencyjny i
  /// maszynisty automatycznie, tak samo jak wpisanie numeru ustawia imię i
  /// nazwisko.
  Widget _contactNameField({
    required TextEditingController nameController,
    required TextEditingController evidenceController,
    required void Function(String driverNumber) setDriverNumber,
  }) {
    final contacts = context.watch<DirectoryProvider>().contacts;
    return Autocomplete<Contact>(
      textEditingController: nameController,
      optionsBuilder: (value) {
        final q = value.text.trim().toLowerCase();
        if (q.length < 2) return const Iterable<Contact>.empty();
        return contacts.where((c) => c.fullName.toLowerCase().contains(q)).take(8);
      },
      displayStringForOption: (c) => c.fullName,
      onSelected: (c) => setState(() {
        evidenceController.text = c.evidenceNumber;
        setDriverNumber(c.driverNumber ?? '');
      }),
      fieldViewBuilder: (context, controller, focusNode, onSubmitted) => TextField(
        controller: controller,
        focusNode: focusNode,
        decoration: const InputDecoration(labelText: 'Imię i nazwisko'),
        autofocus: nameController == _machinistName,
        onChanged: (_) => setState(() {}),
      ),
    );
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
        machinistStrike: _machinistStrike,
      ),
    );
  }

  /// Skreśla obecnie wpisanego maszynistę (np. zgłosił urlop na żądanie) i
  /// czyści pola, żeby instruktor od razu wpisał zastępstwo w to samo
  /// miejsce — bez otwierania kolejnego okna.
  Future<void> _strikeCurrentMachinist() async {
    if (_machinistName.text.trim().isEmpty) return;
    final code = await _pickStrikeCode(context);
    if (code == null || !mounted) return;
    setState(() {
      _machinistStrike = RosterStrike(
        name: _machinistName.text.trim(),
        evidenceNumber: _machinistEvidence.text.trim(),
        code: code,
      );
      _machinistName.clear();
      _machinistEvidence.clear();
      _machinistDriverNumber = '';
    });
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
            Row(
              children: [
                const Text(
                  'Maszynista',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
                ),
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.remove_circle_outline, size: 20),
                  tooltip: 'Skreśl i wpisz zastępstwo',
                  onPressed: _machinistName.text.trim().isEmpty
                      ? null
                      : _strikeCurrentMachinist,
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: _contactNameField(
                    nameController: _machinistName,
                    evidenceController: _machinistEvidence,
                    setDriverNumber: (n) => _machinistDriverNumber = n,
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
            if (_machinistStrike != null) ...[
              const SizedBox(height: 8),
              Chip(
                avatar: const Icon(Icons.history, size: 16),
                label: Text(
                  'Skreślony: ${_machinistStrike!.name} (${_machinistStrike!.code})',
                ),
                onDeleted: () => setState(() => _machinistStrike = null),
              ),
            ],
            const SizedBox(height: 16),
            const Text(
              'Kursant (opcjonalnie)',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
            ),
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: _contactNameField(
                    nameController: _traineeName,
                    evidenceController: _traineeEvidence,
                    setDriverNumber: (n) => _traineeDriverNumber = n,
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
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Anuluj'),
        ),
        FilledButton(onPressed: _save, child: const Text('Zapisz')),
      ],
    );
  }
}

/// Rzymska etykieta zmiany (1→I, 2→II, 3→III) — te same nazwy co na
/// płachcie drużyn, dla spójności między dwiema zakładkami.
String _romanShiftLabel(int shift) => switch (shift) {
  1 => 'I',
  2 => 'II',
  _ => 'III',
};

class _ReliefEntryDialog extends StatefulWidget {
  final ReliefEntry? existing;
  final int defaultShift;
  final VoidCallback? onDelete;

  const _ReliefEntryDialog({
    this.existing,
    this.defaultShift = 1,
    this.onDelete,
  });

  @override
  State<_ReliefEntryDialog> createState() => _ReliefEntryDialogState();
}

class _ReliefEntryDialogState extends State<_ReliefEntryDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _evidenceController;
  late final TextEditingController _noteController;
  late int _shift;
  RosterStrike? _strike;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _nameController = TextEditingController(text: e?.name ?? '');
    _evidenceController = TextEditingController(text: e?.evidenceNumber ?? '');
    _noteController = TextEditingController(text: e?.note ?? '');
    _shift = e?.shift ?? widget.defaultShift;
    _strike = e?.strike;
    // Ta sama para: numer -> imię i nazwisko tutaj, podpowiedzi imienia z
    // uzupełnieniem numeru w _contactNameField poniżej — jak w _ShiftDialog.
    _evidenceController.addListener(_autofillFromEvidence);
    _ensureDirectoryLoaded();
  }

  Future<void> _ensureDirectoryLoaded() async {
    final directory = context.read<DirectoryProvider>();
    if (directory.contacts.isEmpty) await directory.loadContacts();
  }

  // Ta sama reguła co w _ShiftDialog._autofill: gdy numer przestaje pasować
  // do spisu, ręcznie wpisane nazwisko wraca (patrz [EvidenceAutofill]).
  final _autofillTracker = EvidenceAutofill();

  void _autofillFromEvidence() {
    final contact = context
        .read<DirectoryProvider>()
        .findByEvidenceNumber(_evidenceController.text);
    final step = _autofillTracker.onEvidenceChanged(
      currentName: _nameController.text,
      matchedName: contact?.fullName,
      matchedDriverNumber: null,
    );
    if (step.name != null && step.name != _nameController.text) {
      _nameController.text = step.name!;
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _evidenceController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  /// Podpowiedzi ze spisu telefonów w trakcie wpisywania imienia i nazwiska
  /// — wybranie podpowiedzi ustawia numer ewidencyjny automatycznie, tak jak
  /// wpisanie numeru ustawia imię i nazwisko (patrz [_autofillFromEvidence]).
  Widget _contactNameField() {
    final contacts = context.watch<DirectoryProvider>().contacts;
    return Autocomplete<Contact>(
      textEditingController: _nameController,
      optionsBuilder: (value) {
        final q = value.text.trim().toLowerCase();
        if (q.length < 2) return const Iterable<Contact>.empty();
        return contacts.where((c) => c.fullName.toLowerCase().contains(q)).take(8);
      },
      displayStringForOption: (c) => c.fullName,
      onSelected: (c) => setState(() => _evidenceController.text = c.evidenceNumber),
      fieldViewBuilder: (context, controller, focusNode, onSubmitted) => TextField(
        controller: controller,
        focusNode: focusNode,
        decoration: const InputDecoration(labelText: 'Imię i nazwisko'),
        autofocus: true,
      ),
    );
  }

  void _save() {
    if (_nameController.text.trim().isEmpty) return;
    Navigator.pop(
      context,
      ReliefEntry(
        name: _nameController.text.trim(),
        evidenceNumber: _evidenceController.text.trim(),
        note: _noteController.text.trim(),
        shift: _shift,
        strike: _strike,
      ),
    );
  }

  /// Skreśla TEN wpis (np. urlop na żądanie) — patrz [_StrikeRequest]:
  /// [_editReliefEntry] zostawia go wtedy w miejscu (oznaczony jako
  /// skreślony) i od razu otwiera dodawanie zastępstwa, zamiast go
  /// nadpisywać.
  Future<void> _strikeAndReplace() async {
    final code = await _pickStrikeCode(context);
    if (code == null || !mounted) return;
    Navigator.pop(context, _StrikeRequest(code));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? 'Nowy maszynista' : 'Edytuj wpis'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SegmentedButton<int>(
            segments: [1, 2, 3]
                .map(
                  (s) => ButtonSegment(
                    value: s,
                    label: Text('Zmiana ${_romanShiftLabel(s)}'),
                  ),
                )
                .toList(),
            selected: {_shift},
            onSelectionChanged: (selection) =>
                setState(() => _shift = selection.first),
          ),
          const SizedBox(height: 12),
          _contactNameField(),
          TextField(
            controller: _evidenceController,
            decoration: const InputDecoration(labelText: 'Nr ewidencyjny'),
          ),
          TextField(
            controller: _noteController,
            decoration: const InputDecoration(labelText: 'Uwagi (np. godziny)'),
          ),
          if (_strike != null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: Chip(
                avatar: const Icon(Icons.history, size: 16),
                label: Text('Skreślony: ${_strike!.name} (${_strike!.code})'),
                onDeleted: () => setState(() => _strike = null),
              ),
            ),
          ],
        ],
      ),
      actions: [
        if (widget.existing != null && _strike == null)
          TextButton(
            onPressed: _strikeAndReplace,
            child: const Text('Skreśl i zastąp'),
          ),
        if (widget.onDelete != null)
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () {
              Navigator.pop(context);
              widget.onDelete!();
            },
            child: const Text('Usuń'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Anuluj'),
        ),
        FilledButton(onPressed: _save, child: const Text('Zapisz')),
      ],
    );
  }
}
