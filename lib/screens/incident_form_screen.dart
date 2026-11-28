import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repositories/fleet_repository.dart';
import '../data/repositories/schedule_repository.dart';
import '../models/fault_category.dart';
import '../models/fleet_train.dart';
import '../models/incident.dart';
import '../models/line_speed_restriction.dart';
import '../models/metro_line.dart';
import '../models/staff_position.dart';
import '../models/station.dart';
import '../providers/auth_provider.dart';
import '../providers/incident_provider.dart';
import '../providers/shift_provider.dart';
import '../services/line_speed_restriction_sync_service.dart';
import '../utils/station_direction.dart';
import '../utils/szlak_code.dart';

enum _LocationMode { station, szlak }

class IncidentFormScreen extends StatefulWidget {
  const IncidentFormScreen({super.key});

  @override
  State<IncidentFormScreen> createState() => _IncidentFormScreenState();
}

class _IncidentFormScreenState extends State<IncidentFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _descriptionController = TextEditingController();
  final _speedController = TextEditingController();
  final _restrictionReasonController = TextEditingController();
  final _scheduleRepo = ScheduleRepository();
  final _fleetRepo = FleetRepository();
  final _restrictionSync = LineSpeedRestrictionSyncService();

  ReportKind _reportKind = ReportKind.rollingStockFault;
  IncidentSeverity _severity = IncidentSeverity.low;
  bool _isSaving = false;

  List<MetroLine> _lines = [];
  int? _lineId;
  List<Station> _stations = [];
  _LocationMode _locationMode = _LocationMode.station;
  String? _stationCode;
  int? _szlakFromIndex;
  StationTrack _restrictionTrack = StationTrack.ascending;

  List<FleetModelGroup> _modelGroups = [];
  String? _modelGroupId;
  List<FleetTrain> _trainsForGroup = [];
  String? _trainNumber;
  final Set<String> _selectedCars = {};
  FaultCategory? _faultCategory;

  /// "Usterka taboru" nie jest już osobnym przełącznikiem — to jeden z 4
  /// wyborów w [_reportKind].
  bool get _isRollingStockFault => _reportKind == ReportKind.rollingStockFault;

  @override
  void initState() {
    super.initState();
    _loadLines();
    _initModelGroupsAndPrefill();
  }

  Future<void> _initModelGroupsAndPrefill() async {
    await _loadModelGroups();
    if (_reportKind == ReportKind.rollingStockFault) {
      await _prefillRollingStockFromShift();
    }
  }

  /// Numer i typ składu z aktywnej służby (patrz
  /// ShiftProvider.currentTrainNumber) zamiast ręcznego wyboru — pola
  /// zostają edytowalne, to tylko podpowiedź. Cicho nic nie robi, gdy
  /// maszynista nie jest na służbie albo skład nie jest w zestawieniu.
  Future<void> _prefillRollingStockFromShift() async {
    final trainNumber = context.read<ShiftProvider>().currentTrainNumber;
    if (trainNumber == null || trainNumber.isEmpty) return;
    final train = await _fleetRepo.findTrainByNumber(trainNumber);
    if (train == null || !mounted) return;
    await _selectModelGroup(train.modelGroup);
    if (!mounted) return;
    setState(() => _trainNumber = train.number);
  }

  @override
  void dispose() {
    _descriptionController.dispose();
    _speedController.dispose();
    _restrictionReasonController.dispose();
    super.dispose();
  }

  Future<void> _loadLines() async {
    final lines = await _scheduleRepo.getLines();
    if (!mounted) return;
    setState(() => _lines = lines);
    if (lines.isNotEmpty) await _selectLine(lines.first.id!);
  }

  Future<void> _selectLine(int lineId) async {
    final stations = await _scheduleRepo.getStations(lineId);
    if (!mounted) return;
    setState(() {
      _lineId = lineId;
      _stations = stations;
      _stationCode = stations.isNotEmpty ? stations.first.code : null;
      _szlakFromIndex = stations.length > 1 ? 0 : null;
    });
  }

  Future<void> _loadModelGroups() async {
    final groups = await _fleetRepo.getModelGroups();
    if (!mounted) return;
    setState(() => _modelGroups = groups);
  }

  Future<void> _selectModelGroup(String groupId) async {
    final trains = await _fleetRepo.getTrainsForGroup(groupId);
    if (!mounted) return;
    setState(() {
      _modelGroupId = groupId;
      _trainsForGroup = trains;
      _trainNumber = trains.isNotEmpty ? trains.first.number : null;
      _selectedCars.clear();
      _faultCategory = null;
    });
  }

  void _toggleCar(String car) {
    setState(() {
      if (_selectedCars.contains(car)) {
        _selectedCars.remove(car);
      } else {
        _selectedCars.add(car);
      }
    });
  }

  bool get _showsFaultCategory =>
      _modelGroupId == 'siemens' || _modelGroupId == 'skoda';

  FleetTrain? get _selectedTrain {
    if (_trainNumber == null) return null;
    for (final t in _trainsForGroup) {
      if (t.number == _trainNumber) return t;
    }
    return null;
  }

  bool get _isSpeedRestriction => _reportKind == ReportKind.speedRestriction;

  IncidentCategory get _incidentCategory {
    switch (_reportKind) {
      case ReportKind.rollingStockFault:
        return IncidentCategory.technical;
      case ReportKind.lineFault:
        return IncidentCategory.infrastructure;
      case ReportKind.passengerAccident:
        return IncidentCategory.passenger;
      case ReportKind.speedRestriction:
        throw StateError('speedRestriction nie mapuje się na IncidentCategory');
    }
  }

  String _buildLocationText() {
    if (_lineId == null || _stations.isEmpty) return '';
    final line = _lines.firstWhere((l) => l.id == _lineId);
    if (_locationMode == _LocationMode.station && !_isSpeedRestriction) {
      final station = _stations.firstWhere(
        (s) => s.code == _stationCode,
        orElse: () => _stations.first,
      );
      return '${line.name} · Stacja: ${station.name}';
    }
    final fromIndex = _szlakFromIndex ?? 0;
    final from = _stations[fromIndex];
    final to = _stations[fromIndex + 1];
    final code = szlakCode(
      prefix: szlakPrefixForLine(line.name),
      fromStationCode: from.code,
      toStationCode: to.code,
    );
    return '${line.name} · Szlak $code: ${from.name} → ${to.name}';
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    // Stacje wczytują się asynchronicznie z SQLite (na webie przy pierwszym
    // starcie potrafi to chwilę trwać) — zapis przed ich dotarciem dawał
    // zgłoszenie z pustym miejscem zdarzenia, a dla ograniczenia prędkości
    // cichy brak zapisu. Lepiej poprosić o chwilę cierpliwości.
    if (_lineId == null || _stations.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Poczekaj na wczytanie listy stacji i spróbuj ponownie')),
      );
      return;
    }
    setState(() => _isSaving = true);

    final bool saved;
    if (_isSpeedRestriction) {
      saved = await _submitSpeedRestriction();
    } else {
      await _submitIncident();
      // Zwykłe zgłoszenie ląduje w SQLite i dogania chmurę samo
      // (IncidentProvider) — lokalny zapis to już sukces.
      saved = true;
    }

    if (!mounted) return;
    setState(() => _isSaving = false);
    // Przy niepowodzeniu komunikat pokazał już _submitSpeedRestriction;
    // formularz zostaje otwarty z wpisanymi danymi, żeby dało się ponowić.
    if (!saved) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Zgłoszenie zapisane')));
    Navigator.of(context).pop();
  }

  Future<void> _submitIncident() async {
    final incident = Incident(
      timestamp: DateTime.now(),
      category: _incidentCategory,
      severity: _severity,
      location: _buildLocationText(),
      description: _descriptionController.text.trim(),
      shiftId: context.read<ShiftProvider>().activeShift?.id,
      isRollingStockFault: _isRollingStockFault,
      trainModelGroup: _isRollingStockFault ? _modelGroupId : null,
      trainNumber: _isRollingStockFault ? _trainNumber : null,
      affectedCars: _isRollingStockFault
          ? (_selectedTrain?.cars.where(_selectedCars.contains).toList() ??
                const [])
          : const [],
      faultCode: _isRollingStockFault && _showsFaultCategory
          ? _faultCategory?.code
          : null,
    );

    final appUser = context.read<AuthProvider>().appUser;
    await context.read<IncidentProvider>().addIncident(
      incident,
      reporterId: appUser?.uid,
      reporterName: appUser?.hasProfileData == true
          ? appUser!.displayName
          : appUser?.email,
    );
  }

  /// Zgłoszenie osoby zarządzającej ruchem (uprawnienie manageTraffic)
  /// trafia od razu jako aktywne (confirmed); zgłoszenie każdego innego
  /// czeka na potwierdzenie — patrz [initialRestrictionStatusFor] oraz
  /// firestore.rules, gdzie status jest wymuszony wg PRAWDZIWYCH uprawnień
  /// z dokumentu użytkownika, nie ufa temu, co ustawiamy tu po stronie
  /// klienta.
  ///
  /// Zwraca true tylko po POTWIERDZONYM zapisie w Firestore — przy braku
  /// sieci, timeoucie czy braku uprawnień pokazuje przyczynę i zwraca false,
  /// zamiast pozwolić ekranowi ogłosić "Zgłoszenie zapisane".
  Future<bool> _submitSpeedRestriction() async {
    final lineId = _lineId;
    if (lineId == null || _stations.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Wybierz linię i szlak, którego dotyczy ograniczenie')),
      );
      return false;
    }
    final line = _lines.firstWhere((l) => l.id == lineId);
    final fromIndex = _szlakFromIndex ?? 0;
    final from = _stations[fromIndex];
    final to = _stations[fromIndex + 1];
    final speed = int.tryParse(_speedController.text.trim()) ?? 0;

    final appUser = context.read<AuthProvider>().appUser;
    final status = initialRestrictionStatusFor(appUser?.access);
    // Kto sam zarządza ruchem, jest zarazem potwierdzającym własne zgłoszenie.
    final isModerator = status == RestrictionStatus.confirmed;
    final now = DateTime.now();

    final restriction = LineSpeedRestriction(
      id: '', // nadawane przez Firestore przy .add(), nieużywane w toFirestore()
      line: line.name,
      fromStationCode: from.code,
      toStationCode: to.code,
      segmentCode: szlakCode(
        prefix: szlakPrefixForLine(line.name),
        fromStationCode: from.code,
        toStationCode: to.code,
      ),
      track: _restrictionTrack,
      speedKmh: speed,
      reason: _restrictionReasonController.text.trim(),
      reportedByUid: appUser?.uid ?? '',
      reportedByName: appUser?.displayName ?? '',
      reportedByRole: (appUser?.position ?? StaffPosition.maszynista).code,
      status: status,
      confirmedByUid: isModerator ? appUser?.uid : null,
      confirmedByName: isModerator ? appUser?.displayName : null,
      confirmedAt: isModerator ? now : null,
      createdAt: now,
    );
    try {
      await _restrictionSync.create(restriction);
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(describeRestrictionSaveError(e))),
        );
      }
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Zgłoś usterkę / incydent')),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            DropdownButtonFormField<ReportKind>(
              decoration: const InputDecoration(labelText: 'Zgłoszenie'),
              initialValue: _reportKind,
              items: ReportKind.values
                  .map((k) => DropdownMenuItem(value: k, child: Text(k.label)))
                  .toList(),
              onChanged: (value) {
                if (value == null) return;
                setState(() {
                  _reportKind = value;
                  if (value == ReportKind.speedRestriction) {
                    _locationMode = _LocationMode.szlak;
                  }
                });
                if (value == ReportKind.rollingStockFault &&
                    _modelGroupId == null) {
                  _prefillRollingStockFromShift();
                }
              },
            ),
            const SizedBox(height: 24),
            Text('Miejsce', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            _buildLocationPicker(),
            if (_isRollingStockFault) ...[
              const SizedBox(height: 24),
              _buildRollingStockPicker(),
            ],
            if (_isSpeedRestriction) ...[
              const SizedBox(height: 24),
              _buildSpeedRestrictionFields(),
            ] else ...[
              const SizedBox(height: 24),
              DropdownButtonFormField<IncidentSeverity>(
                decoration: const InputDecoration(labelText: 'Priorytet'),
                initialValue: _severity,
                items: IncidentSeverity.values
                    .map(
                      (s) => DropdownMenuItem(value: s, child: Text(s.label)),
                    )
                    .toList(),
                onChanged: (value) => setState(() => _severity = value!),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _descriptionController,
                decoration: const InputDecoration(labelText: 'Opis zdarzenia'),
                maxLines: 5,
                maxLength: 300,
                validator: (value) => (value == null || value.trim().isEmpty)
                    ? 'Podaj opis'
                    : null,
              ),
            ],
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _isSaving || _lineId == null ? null : _submit,
              icon: const Icon(Icons.save),
              label: Text(_isSaving ? 'Zapisywanie...' : 'Zapisz zgłoszenie'),
            ),
          ],
        ),
      ),
    );
  }

  String _szlakOptionLabel(int index) {
    final line = _lines.firstWhere((l) => l.id == _lineId);
    final from = _stations[index];
    final to = _stations[index + 1];
    final code = szlakCode(
      prefix: szlakPrefixForLine(line.name),
      fromStationCode: from.code,
      toStationCode: to.code,
    );
    return '$code: ${from.name} → ${to.name}';
  }

  Widget _buildLocationPicker() {
    if (_lines.isEmpty) return const LinearProgressIndicator();
    // Ograniczenie prędkości zawsze dotyczy odcinka między stacjami, nigdy
    // pojedynczej stacji — dla tego zgłoszenia nie ma wyboru trybu, zawsze
    // szlak (wymuszone też w onChanged wyboru zgłoszenia powyżej).
    final canPickStation = !_isSpeedRestriction;
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<int>(
                decoration: const InputDecoration(labelText: 'Linia'),
                initialValue: _lineId,
                items: _lines
                    .map(
                      (l) => DropdownMenuItem(value: l.id, child: Text(l.name)),
                    )
                    .toList(),
                onChanged: (lineId) {
                  if (lineId != null) _selectLine(lineId);
                },
              ),
            ),
            if (canPickStation) ...[
              const SizedBox(width: 12),
              Expanded(
                child: SegmentedButton<_LocationMode>(
                  segments: const [
                    ButtonSegment(
                      value: _LocationMode.station,
                      label: Text('Stacja'),
                    ),
                    ButtonSegment(
                      value: _LocationMode.szlak,
                      label: Text('Szlak'),
                    ),
                  ],
                  selected: {_locationMode},
                  onSelectionChanged: (selection) =>
                      setState(() => _locationMode = selection.first),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 16),
        if (_locationMode == _LocationMode.station && canPickStation)
          DropdownButtonFormField<String>(
            decoration: const InputDecoration(labelText: 'Stacja'),
            initialValue: _stationCode,
            isExpanded: true,
            items: _stations
                .map(
                  (s) => DropdownMenuItem(value: s.code, child: Text(s.name)),
                )
                .toList(),
            onChanged: (code) => setState(() => _stationCode = code),
          )
        else
          DropdownButtonFormField<int>(
            decoration: const InputDecoration(labelText: 'Szlak'),
            initialValue: _szlakFromIndex,
            isExpanded: true,
            items: [
              for (var i = 0; i < _stations.length - 1; i++)
                DropdownMenuItem(value: i, child: Text(_szlakOptionLabel(i))),
            ],
            onChanged: (index) => setState(() => _szlakFromIndex = index),
          ),
      ],
    );
  }

  Widget _buildSpeedRestrictionFields() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextFormField(
                controller: _speedController,
                decoration: const InputDecoration(labelText: 'Prędkość (km/h)'),
                keyboardType: TextInputType.number,
                validator: (value) {
                  final n = int.tryParse(value?.trim() ?? '');
                  if (n == null || n <= 0) return 'Podaj prędkość';
                  return null;
                },
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: DropdownButtonFormField<StationTrack>(
                decoration: const InputDecoration(labelText: 'Tor'),
                initialValue: _restrictionTrack,
                items: const [
                  DropdownMenuItem(
                    value: StationTrack.ascending,
                    child: Text('Tor 1'),
                  ),
                  DropdownMenuItem(
                    value: StationTrack.descending,
                    child: Text('Tor 2'),
                  ),
                ],
                onChanged: (value) => setState(
                  () => _restrictionTrack = value ?? StationTrack.ascending,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        TextFormField(
          controller: _restrictionReasonController,
          decoration: const InputDecoration(labelText: 'Powód (opcjonalnie)'),
          maxLines: 3,
          maxLength: 300,
        ),
      ],
    );
  }

  Widget _buildRollingStockPicker() {
    return Column(
      children: [
        DropdownButtonFormField<String>(
          decoration: const InputDecoration(labelText: 'Typ pociągu'),
          initialValue: _modelGroupId,
          isExpanded: true,
          items: _modelGroups
              .map((g) => DropdownMenuItem(value: g.id, child: Text(g.label)))
              .toList(),
          onChanged: (groupId) {
            if (groupId != null) _selectModelGroup(groupId);
          },
        ),
        if (_modelGroupId != null) ...[
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            decoration: const InputDecoration(labelText: 'Numer składu'),
            initialValue: _trainNumber,
            isExpanded: true,
            items: _trainsForGroup
                .map(
                  (t) => DropdownMenuItem(
                    value: t.number,
                    child: Text(
                      t.unverified
                          ? '${t.number} (dane niepotwierdzone)'
                          : t.number,
                    ),
                  ),
                )
                .toList(),
            onChanged: (number) => setState(() {
              _trainNumber = number;
              _selectedCars.clear();
              _faultCategory = null;
            }),
          ),
        ],
        if (_selectedTrain != null) ...[
          const SizedBox(height: 16),
          Text(
            'Wybierz wagon(y), których dotyczy usterka (opcjonalnie)',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          _WagonRow(
            cars: _selectedTrain!.cars,
            selectedCars: _selectedCars,
            onToggle: _toggleCar,
          ),
        ],
        if (_showsFaultCategory) ...[
          const SizedBox(height: 16),
          DropdownButtonFormField<FaultCategory>(
            decoration: const InputDecoration(labelText: 'Kategoria usterki'),
            initialValue: _faultCategory,
            items: FaultCategory.values
                .map((c) => DropdownMenuItem(value: c, child: Text(c.code)))
                .toList(),
            onChanged: (value) => setState(() => _faultCategory = value),
          ),
        ],
      ],
    );
  }
}

class _WagonRow extends StatelessWidget {
  final List<String> cars;
  final Set<String> selectedCars;
  final void Function(String car) onToggle;

  const _WagonRow({
    required this.cars,
    required this.selectedCars,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return Row(
      children: [
        for (var i = 0; i < cars.length; i++) ...[
          if (i > 0) const SizedBox(width: 4),
          Expanded(
            child: _WagonBox(
              number: cars[i],
              isDriving: i == 0 || i == cars.length - 1,
              isSelected: selectedCars.contains(cars[i]),
              color: color,
              onTap: () => onToggle(cars[i]),
            ),
          ),
        ],
      ],
    );
  }
}

class _WagonBox extends StatelessWidget {
  final String number;
  final bool isDriving;
  final bool isSelected;
  final Color color;
  final VoidCallback onTap;

  const _WagonBox({
    required this.number,
    required this.isDriving,
    required this.isSelected,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(isDriving ? 12 : 4),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
        decoration: BoxDecoration(
          color: isSelected
              ? color.withValues(alpha: 0.55)
              : color.withValues(alpha: isDriving ? 0.18 : 0.08),
          border: Border.all(color: color, width: isSelected ? 2 : 1),
          borderRadius: BorderRadius.circular(isDriving ? 12 : 4),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isSelected) Icon(Icons.check_circle, size: 14, color: color),
            Text(
              number,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontWeight: isDriving || isSelected
                    ? FontWeight.bold
                    : FontWeight.normal,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
