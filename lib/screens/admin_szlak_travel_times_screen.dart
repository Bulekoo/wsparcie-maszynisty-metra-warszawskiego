import 'package:flutter/material.dart';

import '../data/repositories/schedule_repository.dart';
import '../models/metro_line.dart';
import '../models/station.dart';
import '../models/szlak_travel_times.dart';
import '../services/motion_detection_service.dart';
import '../services/szlak_travel_time_service.dart';
import '../utils/station_direction.dart';

/// Panel administratora: czas przejazdu (w sekundach) między każdą parą
/// sąsiednich stacji danej linii — blokuje ponowne auto-wykrycie odjazdu na
/// tyle długo, ile faktycznie trwa przejazd tego odcinka (patrz
/// MotionDetectionService.cooldown), zamiast jednej sztywnej wartości dla
/// każdego szlaku.
class AdminSzlakTravelTimesScreen extends StatefulWidget {
  const AdminSzlakTravelTimesScreen({super.key});

  @override
  State<AdminSzlakTravelTimesScreen> createState() => _AdminSzlakTravelTimesScreenState();
}

class _AdminSzlakTravelTimesScreenState extends State<AdminSzlakTravelTimesScreen> {
  final _scheduleRepo = ScheduleRepository();
  final _travelTimeService = SzlakTravelTimeService();

  List<MetroLine> _lines = [];
  MetroLine? _selectedLine;
  // Linia, dla której FAKTYCZNIE zbudowano _stations/_controllers — może
  // różnić się od _selectedLine, dopóki trwa wczytywanie. Zapis bierze
  // nazwę stąd, nie z dropdownu: inaczej szybka zmiana M2→M1 zapisywała
  // klucze stacji M2 pod dokumentem M1 (set bez merge kasował realne czasy).
  MetroLine? _loadedLine;
  // Licznik wczytań — wygrywa OSTATNIO wybrana linia, nie ta, której
  // odpowiedź z Firestore przyszła jako ostatnia.
  int _loadGeneration = 0;
  List<Station> _stations = [];
  final Map<String, TextEditingController> _controllers = {};
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _loadLines();
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadLines() async {
    final lines = await _scheduleRepo.getLines();
    if (!mounted) return;
    setState(() {
      _lines = lines;
      _selectedLine = lines.isNotEmpty ? lines.first : null;
    });
    if (_selectedLine != null) await _loadLine(_selectedLine!);
  }

  Future<void> _loadLine(MetroLine line) async {
    final generation = ++_loadGeneration;
    setState(() => _loading = true);
    final stations = await _scheduleRepo.getStations(line.id!);
    stations.sort((a, b) => a.sequence.compareTo(b.sequence));
    final times = await _travelTimeService.get(line.name);
    if (!mounted || generation != _loadGeneration) return;
    for (final c in _controllers.values) {
      c.dispose();
    }
    _controllers.clear();
    for (var i = 0; i < stations.length - 1; i++) {
      final key = _canonicalKey(stations[i].code, stations[i + 1].code);
      final seconds = times.secondsFrom(key);
      _controllers[key] = TextEditingController(
        text: seconds?.toString() ?? MotionDetectionService.defaultCooldown.inSeconds.toString(),
      );
    }
    setState(() {
      _stations = stations;
      _loadedLine = line;
      _loading = false;
    });
  }

  String _canonicalKey(String codeA, String codeB) =>
      stationCodeNumber(codeA) <= stationCodeNumber(codeB) ? codeA : codeB;

  Future<void> _save() async {
    final line = _loadedLine;
    if (line == null || _loading) return;
    setState(() => _saving = true);
    final map = <String, int>{};
    for (final entry in _controllers.entries) {
      final parsed = int.tryParse(entry.value.text.trim());
      if (parsed != null && parsed > 0) map[entry.key] = parsed;
    }
    await _travelTimeService.save(SzlakTravelTimes(line: line.name, secondsByFromStationCode: map));
    if (!mounted) return;
    setState(() => _saving = false);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Czasy przejazdu zapisane')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Czasy przejazdu między stacjami')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: DropdownButtonFormField<MetroLine>(
              decoration: const InputDecoration(labelText: 'Linia'),
              initialValue: _selectedLine,
              items: _lines.map((l) => DropdownMenuItem(value: l, child: Text(l.name))).toList(),
              onChanged: (line) {
                if (line == null) return;
                setState(() => _selectedLine = line);
                _loadLine(line);
              },
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              'Czas w sekundach, zanim auto-wykrywanie odjazdu może zareagować ponownie po '
              'odjeździe z pierwszej stacji — jedna wartość dla obu kierunków. Puste pole = '
              'domyślne 20 sekund.',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: _stations.length - 1,
                    itemBuilder: (context, index) {
                      final from = _stations[index];
                      final to = _stations[index + 1];
                      final key = _canonicalKey(from.code, to.code);
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: Text('${from.name} → ${to.name}', overflow: TextOverflow.ellipsis),
                            ),
                            const SizedBox(width: 12),
                            SizedBox(
                              width: 90,
                              child: TextField(
                                controller: _controllers[key],
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(suffixText: 's', isDense: true),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _saving ? null : _save,
                child: Text(_saving ? 'Zapisywanie...' : 'Zapisz'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
