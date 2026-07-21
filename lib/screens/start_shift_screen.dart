import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/day_type.dart';
import '../models/user_role.dart';
import '../providers/auth_provider.dart';
import '../providers/schedule_provider.dart';
import '../providers/shift_provider.dart';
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
  DayType _dayType = DayTypeCode.fromDate(DateTime.now());
  String? _obiegNumber;
  bool _isStarting = false;
  UserRole? _actingRole;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final schedule = context.read<ScheduleProvider>();
      if (schedule.lines.isEmpty) schedule.loadLines();
    });
  }

  @override
  void dispose() {
    _trainNumberController.dispose();
    super.dispose();
  }

  UserRole get _accountRole => context.read<AuthProvider>().appUser?.role ?? UserRole.maszynista;

  /// Instruktor bywa danego dnia maszynistą, a administrator powinien móc
  /// przetestować obie ścieżki — dlatego dla tych kont pokazujemy wybór roli
  /// "na dziś", zamiast sztywno trzymać się roli przypisanej do konta.
  List<UserRole> get _selectableRoles {
    switch (_accountRole) {
      case UserRole.instruktor:
        return [UserRole.instruktor, UserRole.maszynista];
      case UserRole.administrator:
        return [UserRole.administrator, UserRole.maszynista, UserRole.instruktor];
      case UserRole.maszynista:
      case UserRole.starszyMaszynista:
        return const [];
    }
  }

  UserRole get _effectiveRole => _actingRole ?? _accountRole;

  bool get _isDriver =>
      _effectiveRole == UserRole.maszynista || _effectiveRole == UserRole.starszyMaszynista;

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

  Future<void> _onDayTypeChanged(ScheduleProvider schedule, DayType? dayType) async {
    if (dayType == null) return;
    setState(() {
      _dayType = dayType;
      _obiegNumber = null;
    });
    await schedule.selectDayType(dayType);
    if (mounted) setState(() {});
  }

  Future<void> _onRoleChanged(ScheduleProvider schedule, UserRole? role) async {
    if (role == null) return;
    setState(() {
      _actingRole = role;
      _obiegNumber = null;
    });
    // Dopiero teraz mogło się okazać, że rola "na dziś" to maszynista —
    // trzeba doładować obiegi dla już wybranej linii, bo wcześniej (jako
    // instruktor/administrator) nie były pobierane.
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

    final checklistResult = await Navigator.push<Map<String, int>>(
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
      preChecklistDone: checklistResult['done'],
      preChecklistTotal: checklistResult['total'],
    );

    if (!mounted) return;
    setState(() => _isStarting = false);

    if (success) {
      Navigator.pop(context);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(shift.errorMessage ?? 'Nie udało się rozpocząć służby')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final schedule = context.watch<ScheduleProvider>();
    final isDriver = _isDriver;
    final selectableRoles = _selectableRoles;

    return Scaffold(
      appBar: AppBar(title: const Text('Rozpocznij służbę')),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (selectableRoles.isNotEmpty) ...[
              DropdownButtonFormField<UserRole>(
                decoration: const InputDecoration(labelText: 'Dzisiaj pełnię funkcję'),
                initialValue: _effectiveRole,
                items: selectableRoles
                    .map((r) => DropdownMenuItem(value: r, child: Text(r.label)))
                    .toList(),
                onChanged: (role) => _onRoleChanged(schedule, role),
              ),
              const SizedBox(height: 16),
            ],
            DropdownButtonFormField<int>(
              decoration: const InputDecoration(labelText: 'Linia'),
              initialValue: _lineId,
              items: schedule.lines
                  .map((l) => DropdownMenuItem(value: l.id, child: Text(l.name)))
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
                    .map((d) => DropdownMenuItem(
                          value: d,
                          child: Text(d.label, overflow: TextOverflow.ellipsis),
                        ))
                    .toList(),
                onChanged: (dayType) => _onDayTypeChanged(schedule, dayType),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                decoration: const InputDecoration(labelText: 'Obieg'),
                initialValue: _obiegNumber,
                items: schedule.obiegNumbers
                    .map((o) => DropdownMenuItem(value: o.obiegNumber, child: Text(o.obiegNumber)))
                    .toList(),
                onChanged: _lineId == null ? null : (v) => setState(() => _obiegNumber = v),
                validator: (v) => v == null ? 'Wybierz obieg' : null,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _trainNumberController,
                decoration: const InputDecoration(labelText: 'Numer pociągu'),
                keyboardType: TextInputType.number,
                validator: (v) => (v == null || v.trim().isEmpty) ? 'Podaj numer pociągu' : null,
              ),
            ],
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: (_lineId == null || _isStarting) ? null : _start,
              icon: const Icon(Icons.play_circle_fill),
              label: Text(_isStarting ? 'Rozpoczynanie...' : 'Dalej: checklista'),
            ),
          ],
        ),
      ),
    );
  }
}
