import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/capability.dart';
import '../models/day_type.dart';
import '../models/shift.dart';
import '../models/staff_position.dart';
import '../providers/auth_provider.dart';
import '../providers/checklist_provider.dart';
import '../providers/schedule_provider.dart';
import '../providers/shift_provider.dart';
import '../services/crew_roster_sync_service.dart';
import '../utils/crew_roster_matching.dart';
import '../utils/roster_codes.dart';
import '../utils/start_shift_prefill.dart';
import 'shift_checklist_gate_screen.dart';

class StartShiftScreen extends StatefulWidget {
  const StartShiftScreen({super.key});

  @override
  State<StartShiftScreen> createState() => _StartShiftScreenState();
}

class _StartShiftScreenState extends State<StartShiftScreen> {
  final _formKey = GlobalKey<FormState>();
  final _trainNumberController = TextEditingController();
  int? _lineId;
  DayType _dayType = DayTypeCode.fromServiceDay(DateTime.now());
  String? _obiegNumber;
  bool _isStarting = false;
  StaffPosition? _actingRole;

  /// Czy linia, obieg I pociąg zostały uzupełnione automatycznie z
  /// dzisiejszej płachty — tylko do pokazania informacji w UI, pola zostają
  /// edytowalne (płachta czasem wymaga korekty w ostatniej chwili). Ustawiane
  /// dopiero, gdy faktycznie wszystko się dopasowało — baner "uzupełnione"
  /// nad pustym polem Obieg prowadził prosto na walidator.
  bool _prefilledFromRoster = false;

  /// Znaleziono przydział na płachcie, ale nie dało się go w całości
  /// przełożyć na formularz (kod niepełny albo obiegu nie ma w rozkładzie
  /// dla tego typu dnia) — komunikat do pokazania zamiast zielonego banera.
  String? _rosterMismatch;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final schedule = context.read<ScheduleProvider>();
      if (schedule.lines.isEmpty) await schedule.loadLines();
      if (!mounted) return;
      await _prefillFromRoster(schedule);
    });
  }

  /// Szuka dzisiejszego przydziału tej osoby (po numerze służbowym) na
  /// płachcie którejkolwiek linii i uzupełnia nim linię, obieg i pociąg —
  /// zamiast każdorazowego ręcznego wybierania tego, co i tak jest już
  /// ustalone z góry przez instruktora.
  Future<void> _prefillFromRoster(ScheduleProvider schedule) async {
    final appUser = context.read<AuthProvider>().appUser;
    if (appUser == null || appUser.serviceNumber.isEmpty) return;
    final dateKey = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final crewSync = CrewRosterSyncService();

    // Obie linie naraz — krótsze okno, w którym formularz jest już aktywny,
    // a płachta jeszcze nie przyszła.
    final lines = schedule.lines.toList();
    final rosters = await Future.wait(
      lines.map(
        (line) => crewSync
            .get(line: line.name, date: dateKey)
            .catchError((_) => null),
      ),
    );
    if (!mounted) return;

    for (var i = 0; i < lines.length; i++) {
      final roster = rosters[i];
      if (roster == null) continue;
      final line = lines[i];

      final team = findTeamForServiceNumber(roster, appUser.serviceNumber);
      if (team == null) continue;

      // Jeśli maszynista zdążył cokolwiek wybrać (np. dziś jedzie w
      // zastępstwie innym obiegiem niż na płachcie), jego wybór zostaje —
      // płachta nie może go po cichu nadpisać.
      if (!_formUntouched) return;
      setState(() => _lineId = line.id);
      await schedule.selectLine(line.id!);
      if (!mounted) return;
      if (_isDriver) await schedule.selectDayType(_dayType);
      if (!mounted) return;
      // Przez czas ładowania obiegów pole Obieg było już aktywne — jeśli
      // maszynista coś w nim wybrał albo zmienił linię, nie dotykamy.
      if (_lineId != line.id ||
          _obiegNumber != null ||
          _trainNumberController.text.trim().isNotEmpty) {
        return;
      }

      final code = team.obiegAndTrain;
      final prefill = resolveRosterPrefill(
        code: code,
        obiegNumbers: schedule.obiegNumbers.map((o) => o.obiegNumber),
      );
      setState(() {
        if (prefill != null) {
          _obiegNumber = prefill.obiegNumber;
          _trainNumberController.text = prefill.trainNumber;
        }
        // Kto pełni dziś swoją funkcję (instruktor, inspektor…), a nie
        // jedzie, nie wybiera obiegu ani pociągu — liczy się sama linia.
        if (!_isDriver || (prefill?.isComplete ?? false)) {
          _prefilledFromRoster = true;
        } else {
          _rosterMismatch = prefill == null
              ? 'Jesteś na dzisiejszej płachcie linii ${line.name}, ale kod '
                    '„$code” jest niepełny — obieg i pociąg wybierz ręcznie.'
              : 'Jesteś na dzisiejszej płachcie linii ${line.name} (kod $code), '
                    'ale obiegu ${obiegPart(code)} nie ma w rozkładzie dla '
                    'typu dnia „${_dayType.label}” — wybierz obieg ręcznie.';
        }
      });
      return;
    }
  }

  bool get _formUntouched => isStartShiftFormUntouched(
    lineId: _lineId,
    obiegNumber: _obiegNumber,
    trainNumberText: _trainNumberController.text,
  );

  @override
  void dispose() {
    _trainNumberController.dispose();
    super.dispose();
  }

  /// Brak wczytanego konta (ekran i tak jest osiągalny tylko po
  /// zalogowaniu) → domyślny UserAccess, czyli maszynista: ta sama bezpieczna
  /// ścieżka z checklistą, co dawniej.
  UserAccess get _access =>
      context.read<AuthProvider>().appUser?.access ?? const UserAccess();

  /// „Jako kto dziś" — kto nie jeździ z urzędu, ale ma uprawnienie do jazdy
  /// (instruktor, inspektor, mistrz płacht…), bywa danego dnia maszynistą, a
  /// administrator aplikacji powinien móc przetestować obie ścieżki. Dlatego
  /// takim kontom pokazujemy wybór „na dziś", zamiast sztywno trzymać się
  /// stanowiska z konta. Reguły wyboru: [shiftRoleChoices].
  List<StaffPosition> get _roleChoices => shiftRoleChoices(_access);

  StaffPosition get _effectiveRole => _actingRole ?? _roleChoices.first;

  bool get _isDriver => _effectiveRole.isDriver;

  Future<void> _onLineChanged(ScheduleProvider schedule, int? lineId) async {
    if (lineId == null) return;
    setState(() {
      _lineId = lineId;
      _obiegNumber = null;
    });
    await schedule.selectLine(lineId);
    if (_isDriver) await schedule.selectDayType(_dayType);
    if (mounted) setState(() {});
  }

  Future<void> _onDayTypeChanged(
    ScheduleProvider schedule,
    DayType? dayType,
  ) async {
    if (dayType == null) return;
    setState(() {
      _dayType = dayType;
      _obiegNumber = null;
    });
    await schedule.selectDayType(dayType);
    if (mounted) setState(() {});
  }

  Future<void> _onRoleChanged(
    ScheduleProvider schedule,
    StaffPosition? role,
  ) async {
    if (role == null) return;
    setState(() {
      _actingRole = role;
      _obiegNumber = null;
    });
    // Dopiero teraz mogło się okazać, że "na dziś" to maszynista — trzeba
    // doładować obiegi dla już wybranej linii, bo wcześniej (przy służbie
    // bez jazdy) nie były pobierane.
    if (_isDriver && _lineId != null) await schedule.selectDayType(_dayType);
    if (mounted) setState(() {});
  }

  Future<void> _start() async {
    final isDriver = _isDriver;
    if (isDriver && !_formKey.currentState!.validate()) return;
    if (_lineId == null) return;

    final schedule = context.read<ScheduleProvider>();
    final line = schedule.lines.firstWhere((l) => l.id == _lineId);

    setState(() => _isStarting = true);

    // Kto pełni dziś swoją funkcję (instruktor, inspektor, mistrz płacht…),
    // a nie zastępuje maszynisty, nie jeździ pociągiem, więc checklista
    // przed jazdą go nie dotyczy — pomijamy ekran całkiem.
    Map<String, int>? checklistResult;
    if (isDriver) {
      // Zaznaczenia z poprzedniej służby, której zakończenie ominęło to
      // urządzenie (zakończona na webie, offline, apka ubita), nie mogą
      // wejść do dzisiejszej bramki jako już wykonane — patrz
      // ChecklistProvider.resetIfStaleBeforeShiftStart.
      final checklistProvider = context.read<ChecklistProvider>();
      await checklistProvider.resetIfStaleBeforeShiftStart(
        hasActiveShift: context.read<ShiftProvider>().activeShift != null,
      );
      if (!mounted) return;
      checklistResult = await Navigator.push<Map<String, int>>(
        context,
        MaterialPageRoute(
          builder: (_) => const ShiftChecklistGateScreen(
            category: 'przed_jazda',
            title: 'Przed rozpoczęciem służby',
            ctaLabel: 'Rozpocznij służbę',
          ),
        ),
      );

      if (!mounted) return;
      if (checklistResult == null) {
        setState(() => _isStarting = false);
        return;
      }
    }

    final auth = context.read<AuthProvider>();
    final appUser = auth.appUser!;
    final shift = context.read<ShiftProvider>();

    final success = await shift.startShift(
      uid: appUser.uid,
      driverName: appUser.displayName,
      role: _effectiveRole,
      lineId: line.id!,
      lineName: line.name,
      dayTypeCode: isDriver ? _dayType.code : null,
      obiegNumber: isDriver ? _obiegNumber : null,
      trainNumber: isDriver ? _trainNumberController.text.trim() : null,
      serviceNumber: isDriver ? appUser.serviceNumber : null,
      preChecklistDone: checklistResult?['done'],
      preChecklistTotal: checklistResult?['total'],
    );

    if (!mounted) return;
    setState(() => _isStarting = false);

    if (success) {
      if (isDriver) await context.read<ChecklistProvider>().markShiftStarted();
      if (!mounted) return;
      Navigator.pop(context);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(shift.errorMessage ?? 'Nie udało się rozpocząć służby'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final schedule = context.watch<ScheduleProvider>();
    final isDriver = _isDriver;
    final roleChoices = _roleChoices;

    return Scaffold(
      appBar: AppBar(title: const Text('Rozpocznij służbę')),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_prefilledFromRoster) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.green.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.green),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.event_available, color: Colors.green, size: 18),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Linia, obieg i pociąg uzupełnione z dzisiejszej płachty — popraw, jeśli coś się zmieniło.',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
            if (_rosterMismatch != null) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.amber),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.info_outline, color: Colors.amber, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _rosterMismatch!,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
            // Jedna możliwość (stanowisko jeżdżące z urzędu) = nie ma o co
            // pytać.
            if (roleChoices.length > 1) ...[
              DropdownButtonFormField<StaffPosition>(
                decoration: const InputDecoration(
                  labelText: 'Dzisiaj pełnię funkcję',
                ),
                initialValue: _effectiveRole,
                items: roleChoices
                    .map(
                      (r) => DropdownMenuItem(value: r, child: Text(r.label)),
                    )
                    .toList(),
                onChanged: (role) => _onRoleChanged(schedule, role),
              ),
              const SizedBox(height: 16),
            ],
            DropdownButtonFormField<int>(
              decoration: const InputDecoration(labelText: 'Linia'),
              initialValue: _lineId,
              items: schedule.lines
                  .map(
                    (l) => DropdownMenuItem(value: l.id, child: Text(l.name)),
                  )
                  .toList(),
              onChanged: (lineId) => _onLineChanged(schedule, lineId),
              validator: (v) => v == null ? 'Wybierz linię' : null,
            ),
            if (isDriver) ...[
              const SizedBox(height: 16),
              DropdownButtonFormField<DayType>(
                decoration: const InputDecoration(labelText: 'Typ dnia'),
                initialValue: _dayType,
                isExpanded: true,
                items: DayType.values
                    .map(
                      (d) => DropdownMenuItem(
                        value: d,
                        child: Text(d.label, overflow: TextOverflow.ellipsis),
                      ),
                    )
                    .toList(),
                onChanged: (dayType) => _onDayTypeChanged(schedule, dayType),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                decoration: const InputDecoration(labelText: 'Obieg'),
                initialValue: _obiegNumber,
                items: schedule.obiegNumbers
                    .map(
                      (o) => DropdownMenuItem(
                        value: o.obiegNumber,
                        child: Text(o.obiegNumber),
                      ),
                    )
                    .toList(),
                onChanged: _lineId == null
                    ? null
                    : (v) => setState(() => _obiegNumber = v),
                validator: (v) => v == null ? 'Wybierz obieg' : null,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _trainNumberController,
                decoration: const InputDecoration(labelText: 'Numer pociągu'),
                keyboardType: TextInputType.number,
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? 'Podaj numer pociągu'
                    : null,
              ),
            ],
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: (_lineId == null || _isStarting) ? null : _start,
              icon: const Icon(Icons.play_circle_fill),
              label: Text(
                _isStarting ? 'Rozpoczynanie...' : 'Dalej: checklista',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
