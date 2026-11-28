import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repositories/schedule_repository.dart';
import '../models/driving_stats_result.dart';
import '../models/fleet_train.dart';
import '../models/metro_line.dart';
import '../models/staff_position.dart';
import '../models/station.dart';
import '../providers/auth_provider.dart';
import '../services/driving_stats_service.dart';
import 'change_password_screen.dart';
import 'device_sensors_screen.dart';

/// Dane tożsamości (imię, nazwisko, numer służbowy, numer maszynisty)
/// pochodzą ze spisu telefonów i ustawia je wyłącznie administrator — tu są
/// tylko do odczytu (patrz firestore.rules). Maszynista edytuje sam siebie
/// tylko w zakresie kontaktu i stacji macierzystej.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _formKey = GlobalKey<FormState>();
  final _scheduleRepo = ScheduleRepository();
  late final TextEditingController _phoneNumberController;
  late final TextEditingController _secondaryPhoneController;

  List<MetroLine> _lines = [];
  int? _homeLineId;
  List<Station> _homeStations = [];
  String? _homeStationCode;
  DrivingStatsResult? _stats;

  @override
  void initState() {
    super.initState();
    final appUser = context.read<AuthProvider>().appUser!;
    _phoneNumberController = TextEditingController(text: appUser.phoneNumber);
    _secondaryPhoneController = TextEditingController(text: appUser.secondaryPhone);
    _loadLines(appUser.homeStationLine, appUser.homeStationCode);
    _loadStats(appUser.uid);
  }

  Future<void> _loadStats(String uid) async {
    final stats = await DrivingStatsService().getStatsForUser(uid);
    if (mounted) setState(() => _stats = stats);
  }

  Future<void> _loadLines(String savedLineName, String savedStationCode) async {
    final lines = await _scheduleRepo.getLines();
    if (!mounted) return;
    setState(() => _lines = lines);
    if (lines.isEmpty) return;
    final match = lines.where((l) => l.name == savedLineName);
    final selectedLine = match.isNotEmpty ? match.first : lines.first;
    await _selectHomeLine(
      selectedLine.id!,
      initialStationCode: match.isNotEmpty ? savedStationCode : null,
    );
  }

  Future<void> _selectHomeLine(int lineId, {String? initialStationCode}) async {
    final stations = await _scheduleRepo.getStations(lineId);
    if (!mounted) return;
    setState(() {
      _homeLineId = lineId;
      _homeStations = stations;
      _homeStationCode =
          stations.any((s) => s.code == initialStationCode) ? initialStationCode : null;
    });
  }

  @override
  void dispose() {
    _phoneNumberController.dispose();
    _secondaryPhoneController.dispose();
    super.dispose();
  }

  Future<void> _save(AuthProvider auth) async {
    if (!_formKey.currentState!.validate()) return;
    final line = _lines.where((l) => l.id == _homeLineId);
    final success = await auth.updateProfile(
      phoneNumber: _phoneNumberController.text.trim(),
      secondaryPhone: _secondaryPhoneController.text.trim(),
      homeStationLine: line.isNotEmpty ? line.first.name : '',
      homeStationCode: _homeStationCode ?? '',
    );
    if (success && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Profil zapisany')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final appUser = auth.appUser!;

    return Scaffold(
      appBar: AppBar(title: const Text('Mój profil')),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              appUser.email,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.grey),
            ),
            const SizedBox(height: 20),
            Text('Dane osobowe', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
              'Ustawia administrator na podstawie spisu telefonów — zgłoś mu, jeśli są nieaktualne.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.grey),
            ),
            const SizedBox(height: 12),
            _ReadOnlyField(label: 'Imię i nazwisko', value: appUser.displayName),
            const SizedBox(height: 12),
            // Stanowisko, a nie dawna rola. „Administrator aplikacji” to nie
            // stanowisko, tylko flaga obok niego — stąd dopisek, a nie
            // osobna wartość w tym polu.
            _ReadOnlyField(
              label: 'Stanowisko',
              value: appUser.isAdmin
                  ? '${appUser.position.label} · administrator aplikacji'
                  : appUser.position.label,
            ),
            const SizedBox(height: 12),
            _ReadOnlyField(
              label: 'Numer służbowy',
              value: appUser.serviceNumber.isNotEmpty ? appUser.serviceNumber : '—',
            ),
            const SizedBox(height: 12),
            _ReadOnlyField(
              label: 'Numer maszynisty',
              value: appUser.licenseNumber.isNotEmpty
                  ? appUser.licenseNumber
                  : (appUser.licenseStatus.isNotEmpty ? appUser.licenseStatus : '—'),
            ),
            const Divider(height: 32),
            Text('Dane kontaktowe', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 12),
            TextFormField(
              controller: _phoneNumberController,
              decoration: const InputDecoration(
                labelText: 'Numer telefonu',
                hintText: 'np. 600100200',
                counterText: '',
              ),
              keyboardType: TextInputType.phone,
              maxLength: 9,
              validator: (v) => (v == null || !RegExp(r'^\d{9}$').hasMatch(v))
                  ? 'Podaj 9-cyfrowy numer telefonu'
                  : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _secondaryPhoneController,
              decoration: const InputDecoration(
                labelText: 'Dodatkowy numer telefonu',
                hintText: 'opcjonalnie',
                counterText: '',
              ),
              keyboardType: TextInputType.phone,
              maxLength: 9,
              validator: (v) => (v == null || v.trim().isEmpty || RegExp(r'^\d{9}$').hasMatch(v))
                  ? null
                  : 'Podaj 9-cyfrowy numer telefonu',
            ),
            const Divider(height: 32),
            Text('Stacja macierzysta', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 12),
            _buildHomeStationPicker(),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: auth.isSubmitting ? null : () => _save(auth),
              icon: const Icon(Icons.save),
              label: Text(auth.isSubmitting ? 'Zapisywanie...' : 'Zapisz'),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ChangePasswordScreen()),
              ),
              icon: const Icon(Icons.lock_reset),
              label: const Text('Zmień hasło'),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const DeviceSensorsScreen()),
              ),
              icon: const Icon(Icons.sensors),
              label: const Text('Czujniki urządzenia'),
            ),
            const Divider(height: 32),
            Text('Statystyki jazdy', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 12),
            _buildStats(),
            if (auth.errorMessage != null) ...[
              const SizedBox(height: 16),
              Text(
                auth.errorMessage!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHomeStationPicker() {
    if (_lines.isEmpty) return const LinearProgressIndicator();
    return Column(
      children: [
        DropdownButtonFormField<int>(
          decoration: const InputDecoration(labelText: 'Linia'),
          initialValue: _homeLineId,
          items: _lines.map((l) => DropdownMenuItem(value: l.id, child: Text(l.name))).toList(),
          onChanged: (lineId) {
            if (lineId != null) _selectHomeLine(lineId);
          },
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          decoration: const InputDecoration(labelText: 'Stacja'),
          initialValue: _homeStationCode,
          isExpanded: true,
          items: [
            const DropdownMenuItem<String>(value: null, child: Text('— nie wybrano —')),
            ..._homeStations.map((s) => DropdownMenuItem(value: s.code, child: Text(s.name))),
          ],
          onChanged: (code) => setState(() => _homeStationCode = code),
        ),
      ],
    );
  }

  Widget _buildStats() {
    final stats = _stats;
    if (stats == null) return const LinearProgressIndicator();
    if (stats.totalShifts == 0) {
      return Text(
        'Brak jeszcze zakończonych służb.',
        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.grey),
      );
    }
    final km1 = stats.kmByLine['M1'];
    final km2 = stats.kmByLine['M2'];
    final splitParts = [
      if (km1 != null) 'M1: ${km1.round()} km',
      if (km2 != null) 'M2: ${km2.round()} km',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ReadOnlyField(
          label: 'Przejechane km',
          value: '${stats.totalKm.round()} km'
              '${splitParts.isNotEmpty ? ' (${splitParts.join(', ')})' : ''}',
        ),
        const SizedBox(height: 12),
        _ReadOnlyField(label: 'Zakończone służby', value: '${stats.totalShifts}'),
        const SizedBox(height: 12),
        _ReadOnlyField(
          label: 'Punktualność',
          value: '${stats.onTimePercentage.round()}%',
        ),
        if (stats.mostDrivenModelGroup != null) ...[
          const SizedBox(height: 12),
          _ReadOnlyField(
            label: 'Najczęściej prowadzony',
            value: '${FleetModelGroup.knownLabels[stats.mostDrivenModelGroup] ?? stats.mostDrivenModelGroup} '
                '(${stats.mostDrivenModelGroupCount} służb)',
          ),
        ],
      ],
    );
  }
}

class _ReadOnlyField extends StatelessWidget {
  final String label;
  final String value;

  const _ReadOnlyField({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return InputDecorator(
      decoration: InputDecoration(labelText: label),
      child: Text(value),
    );
  }
}
