import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repositories/fleet_repository.dart';
import '../data/repositories/schedule_repository.dart';
import '../models/fault_category.dart';
import '../models/fleet_train.dart';
import '../models/incident.dart';
import '../models/metro_line.dart';
import '../models/station.dart';
import '../providers/auth_provider.dart';
import '../providers/incident_provider.dart';
import '../providers/shift_provider.dart';

enum _LocationMode { station, szlak }

class IncidentFormScreen extends StatefulWidget {
  const IncidentFormScreen({super.key});

  @override
  State<IncidentFormScreen> createState() => _IncidentFormScreenState();
}

class _IncidentFormScreenState extends State<IncidentFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _descriptionController = TextEditingController();
  final _scheduleRepo = ScheduleRepository();
  final _fleetRepo = FleetRepository();

  IncidentCategory _category = IncidentCategory.technical;
  IncidentSeverity _severity = IncidentSeverity.low;
  bool _isSaving = false;

  List<MetroLine> _lines = [];
  int? _lineId;
  List<Station> _stations = [];
  _LocationMode _locationMode = _LocationMode.station;
  String? _stationCode;
  int? _szlakFromIndex;

  bool _isRollingStockFault = false;
  List<FleetModelGroup> _modelGroups = [];
  String? _modelGroupId;
  List<FleetTrain> _trainsForGroup = [];
  String? _trainNumber;
  final Set<String> _selectedCars = {};
  FaultCategory? _faultCategory;

  @override
  void initState() {
    super.initState();
    _loadLines();
    _loadModelGroups();
  }

  @override
  void dispose() {
    _descriptionController.dispose();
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

  bool get _showsFaultCategory => _modelGroupId == 'siemens' || _modelGroupId == 'skoda';

  FleetTrain? get _selectedTrain {
    if (_trainNumber == null) return null;
    for (final t in _trainsForGroup) {
      if (t.number == _trainNumber) return t;
    }
    return null;
  }

  String _buildLocationText() {
    if (_lineId == null || _stations.isEmpty) return '';
    final line = _lines.firstWhere((l) => l.id == _lineId);
    if (_locationMode == _LocationMode.station) {
      final station = _stations.firstWhere((s) => s.code == _stationCode, orElse: () => _stations.first);
      return '${line.name} · Stacja: ${station.name}';
    }
    final fromIndex = _szlakFromIndex ?? 0;
    final from = _stations[fromIndex];
    final to = _stations[fromIndex + 1];
    return '${line.name} · Szlak: ${from.name} → ${to.name}';
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _isSaving = true);

    final incident = Incident(
      timestamp: DateTime.now(),
      category: _category,
      severity: _severity,
      location: _buildLocationText(),
      description: _descriptionController.text.trim(),
      shiftId: context.read<ShiftProvider>().activeShift?.id,
      isRollingStockFault: _isRollingStockFault,
      trainModelGroup: _isRollingStockFault ? _modelGroupId : null,
      trainNumber: _isRollingStockFault ? _trainNumber : null,
      affectedCars: _isRollingStockFault
          ? (_selectedTrain?.cars.where(_selectedCars.contains).toList() ?? const [])
          : const [],
      faultCode: _isRollingStockFault && _showsFaultCategory ? _faultCategory?.code : null,
    );

    final appUser = context.read<AuthProvider>().appUser;
    await context.read<IncidentProvider>().addIncident(
          incident,
          reporterId: appUser?.uid,
          reporterName: appUser?.hasProfileData == true ? appUser!.displayName : appUser?.email,
        );

    if (!mounted) return;
    setState(() => _isSaving = false);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Zgłoszenie zapisane')),
    );
    Navigator.of(context).pop();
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
            Text('Miejsce', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            _buildLocationPicker(),
            const SizedBox(height: 24),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Usterka dotyczy taboru'),
              subtitle: const Text('Wskaż konkretny skład, jeśli usterka dotyczy pojazdu'),
              value: _isRollingStockFault,
              onChanged: (value) => setState(() => _isRollingStockFault = value),
            ),
            if (_isRollingStockFault) ...[
              const SizedBox(height: 8),
              _buildRollingStockPicker(),
            ],
            const SizedBox(height: 24),
            DropdownButtonFormField<IncidentCategory>(
              decoration: const InputDecoration(labelText: 'Kategoria'),
              initialValue: _category,
              items: IncidentCategory.values
                  .map((c) => DropdownMenuItem(value: c, child: Text(c.label)))
                  .toList(),
              onChanged: (value) => setState(() => _category = value!),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<IncidentSeverity>(
              decoration: const InputDecoration(labelText: 'Priorytet'),
              initialValue: _severity,
              items: IncidentSeverity.values
                  .map((s) => DropdownMenuItem(value: s, child: Text(s.label)))
                  .toList(),
              onChanged: (value) => setState(() => _severity = value!),
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _descriptionController,
              decoration: const InputDecoration(labelText: 'Opis zdarzenia'),
              maxLines: 5,
              maxLength: 300,
              validator: (value) =>
                  (value == null || value.trim().isEmpty) ? 'Podaj opis' : null,
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _isSaving ? null : _submit,
              icon: const Icon(Icons.save),
              label: Text(_isSaving ? 'Zapisywanie...' : 'Zapisz zgłoszenie'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLocationPicker() {
    if (_lines.isEmpty) return const LinearProgressIndicator();
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<int>(
                decoration: const InputDecoration(labelText: 'Linia'),
                initialValue: _lineId,
                items: _lines.map((l) => DropdownMenuItem(value: l.id, child: Text(l.name))).toList(),
                onChanged: (lineId) {
                  if (lineId != null) _selectLine(lineId);
                },
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: SegmentedButton<_LocationMode>(
                segments: const [
                  ButtonSegment(value: _LocationMode.station, label: Text('Stacja')),
                  ButtonSegment(value: _LocationMode.szlak, label: Text('Szlak')),
                ],
                selected: {_locationMode},
                onSelectionChanged: (selection) => setState(() => _locationMode = selection.first),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (_locationMode == _LocationMode.station)
          DropdownButtonFormField<String>(
            decoration: const InputDecoration(labelText: 'Stacja'),
            initialValue: _stationCode,
            isExpanded: true,
            items: _stations
                .map((s) => DropdownMenuItem(value: s.code, child: Text(s.name)))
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
                DropdownMenuItem(
                  value: i,
                  child: Text('${_stations[i].name} → ${_stations[i + 1].name}'),
                ),
            ],
            onChanged: (index) => setState(() => _szlakFromIndex = index),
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
                .map((t) => DropdownMenuItem(
                      value: t.number,
                      child: Text(t.unverified ? '${t.number} (dane niepotwierdzone)' : t.number),
                    ))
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
                fontWeight: isDriving || isSelected ? FontWeight.bold : FontWeight.normal,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
