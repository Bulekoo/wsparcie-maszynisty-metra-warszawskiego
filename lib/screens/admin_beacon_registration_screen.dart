import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:provider/provider.dart';

import '../data/repositories/schedule_repository.dart';
import '../models/beacon_registry_entry.dart';
import '../models/metro_line.dart';
import '../models/station.dart';
import '../providers/auth_provider.dart';
import '../providers/schedule_provider.dart';
import '../services/beacon_permission_service.dart';
import '../services/beacon_registry_sync_service.dart';
import '../utils/beacon_matching.dart';
import '../utils/station_direction.dart';

/// Rejestracja "administrator obchodzi stacje" — z poziomu telefonu wybiera
/// linię/stację/tor, skanuje pobliskie nadajniki BLE (publiczna
/// infrastruktura, np. te same co pod Navigo — tylko pasywnie nasłuchujemy)
/// i przypisuje właściwy do rejestru. Tylko natywnie: Web Bluetooth nie
/// działa w Safari/iOS.
class AdminBeaconRegistrationScreen extends StatefulWidget {
  const AdminBeaconRegistrationScreen({super.key});

  @override
  State<AdminBeaconRegistrationScreen> createState() =>
      _AdminBeaconRegistrationScreenState();
}

class _AdminBeaconRegistrationScreenState
    extends State<AdminBeaconRegistrationScreen> {
  final _scheduleRepository = ScheduleRepository();
  final _beaconSync = BeaconRegistrySyncService();
  final _permission = BeaconPermissionService();

  int? _lineId;
  String? _lineName;
  List<Station> _stations = [];
  Station? _selectedStation;
  StationTrack _selectedTrack = StationTrack.ascending;

  StreamSubscription<List<ScanResult>>? _scanResultsSub;
  StreamSubscription<bool>? _isScanningSub;
  final Map<String, ScanResult> _scanResultsByRemoteId = {};
  bool _scanning = false;

  // Utworzony RAZ, nie przy każdym build() — ekran robi setState (a więc
  // rebuild) przy każdym kolejnym wyniku skanowania BLE, czyli często
  // wielokrotnie na sekundę podczas skanowania; gdyby watchAll() było
  // wołane wprost w StreamBuilder.stream, każdy taki rebuild zaczynałby
  // nowe nasłuchiwanie Firestore od zera (StreamBuilder resetuje dane do
  // czasu pierwszego zdarzenia z NOWEGO strumienia) — lista zarejestrowanych
  // nadajników wyglądałaby na pustą/nie odświeżoną, mimo że zapis w
  // Firestore się powiódł.
  late final Stream<List<BeaconRegistryEntry>> _registryStream = _beaconSync.watchAll();

  @override
  void initState() {
    super.initState();
    if (!kIsWeb) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadLines());
    }
  }

  Future<void> _loadLines() async {
    final schedule = context.read<ScheduleProvider>();
    if (schedule.lines.isEmpty) await schedule.loadLines();
    if (!mounted || schedule.lines.isEmpty) return;
    await _selectLine(schedule.lines.first);
  }

  Future<void> _selectLine(MetroLine line) async {
    if (line.id == null) return;
    final stations = await _scheduleRepository.getStations(line.id!);
    stations.sort(
      (a, b) => stationCodeNumber(a.code).compareTo(stationCodeNumber(b.code)),
    );
    if (!mounted) return;
    setState(() {
      _lineId = line.id;
      _lineName = line.name;
      _stations = stations;
      _selectedStation = stations.isNotEmpty ? stations.first : null;
    });
  }

  Future<void> _toggleScan() async {
    if (_scanning) {
      await FlutterBluePlus.stopScan();
      return;
    }
    final granted = await _permission.requestIfNeeded();
    if (!granted) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Brak zgody na Bluetooth')),
        );
      }
      return;
    }
    setState(() => _scanResultsByRemoteId.clear());
    _isScanningSub ??= FlutterBluePlus.isScanning.listen((scanning) {
      if (mounted) setState(() => _scanning = scanning);
    });
    _scanResultsSub ??= FlutterBluePlus.scanResults.listen((results) {
      if (!mounted) return;
      setState(() {
        for (final r in results) {
          _scanResultsByRemoteId[r.device.remoteId.str] = r;
        }
      });
    });
    try {
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 30));
    } catch (_) {
      // Zgoda na Bluetooth nie oznacza włączonego adaptera (na iOS
      // Permission.bluetooth jest "granted" także przy wyłączonym BT) —
      // startScan rzuca wtedy wyjątek, który z nieawaitowanego onPressed
      // ginął bez śladu: przycisk dalej "Skanuj", lista pusta, a administrator
      // uznawał, że na peronie nie ma nadajników.
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Nie udało się uruchomić skanowania — włącz Bluetooth i sprawdź uprawnienia aplikacji'),
        ),
      );
    }
  }

  @override
  void dispose() {
    _scanResultsSub?.cancel();
    _isScanningSub?.cancel();
    if (!kIsWeb && FlutterBluePlus.isScanningNow) {
      unawaited(FlutterBluePlus.stopScan());
    }
    super.dispose();
  }

  String _trackLabel(StationTrack track) => track == StationTrack.ascending
      ? 'Tor 1 (rosnące numery stacji)'
      : 'Tor 2 (malejące numery stacji)';

  Future<void> _assign(ScanResult result) async {
    final station = _selectedStation;
    final lineName = _lineName;
    if (station == null || lineName == null) return;
    final matchIdentifier = deriveBeaconMatchIdentifier(result);
    final advName = result.advertisementData.advName;
    final distanceLabel = beaconDistanceLabel(
      estimateBeaconDistanceMeters(result),
    );

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Przypisać nadajnik?'),
        content: Text(
          '$lineName • ${station.code} (${station.name})\n${_trackLabel(_selectedTrack)}\n\n'
          'Urządzenie: ${advName.isNotEmpty ? advName : "(bez nazwy)"}\n'
          'RSSI: ${result.rssi}${distanceLabel.isNotEmpty ? ' ($distanceLabel)' : ''}'
          '${isRemoteIdFallback(matchIdentifier) ? '\n\nUWAGA: ten nadajnik nie rozgłasza nazwy ani danych producenta — dopasowanie oprze się o identyfikator urządzenia, który MOŻE różnić się między telefonami (zwłaszcza na iOS). Warto sprawdzić na drugim telefonie przed zaufaniem tej rejestracji.' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Anuluj'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Przypisz'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final appUser = context.read<AuthProvider>().appUser;
    final entry = BeaconRegistryEntry(
      line: lineName,
      stationCode: station.code,
      track: _selectedTrack,
      matchIdentifier: matchIdentifier,
      beaconLabel: advName.isNotEmpty ? advName : station.code,
      remoteId: result.device.remoteId.str,
      rssiAtRegistration: result.rssi,
      registeredAt: DateTime.now(),
      registeredByUid: appUser?.uid ?? '',
      registeredByName: appUser?.displayName ?? '',
    );
    try {
      await _beaconSync.upsert(entry);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nie udało się zapisać przypisania — sprawdź uprawnienia/połączenie')),
      );
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Przypisano nadajnik do ${station.code} (${_trackLabel(_selectedTrack)})',
        ),
      ),
    );
  }

  Future<void> _confirmDelete(BeaconRegistryEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Usunąć rejestrację?'),
        content: Text(
          '${entry.line} • ${entry.stationCode} • ${_trackLabel(entry.track)}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Anuluj'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Usuń'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _beaconSync.delete(entry.docId);
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) {
      return Scaffold(
        appBar: AppBar(title: const Text('Beacony BLE stacji')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Niedostępne w wersji przeglądarkowej — użyj aplikacji natywnej (iOS/Android).',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }

    final schedule = context.watch<ScheduleProvider>();
    final sortedResults = _scanResultsByRemoteId.values.toList()
      ..sort((a, b) => b.rssi.compareTo(a.rssi));

    return Scaffold(
      appBar: AppBar(title: const Text('Beacony BLE stacji')),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          DropdownButtonFormField<int>(
            decoration: const InputDecoration(labelText: 'Linia'),
            initialValue: _lineId,
            items: schedule.lines
                .map((l) => DropdownMenuItem(value: l.id, child: Text(l.name)))
                .toList(),
            onChanged: (id) {
              final line = schedule.lines.firstWhere((l) => l.id == id);
              _selectLine(line);
            },
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<Station>(
            decoration: const InputDecoration(labelText: 'Stacja'),
            initialValue: _selectedStation,
            isExpanded: true,
            items: _stations
                .map(
                  (s) => DropdownMenuItem(
                    value: s,
                    child: Text('${s.code} — ${s.name}'),
                  ),
                )
                .toList(),
            onChanged: (s) => setState(() => _selectedStation = s),
          ),
          const SizedBox(height: 8),
          SegmentedButton<StationTrack>(
            segments: const [
              ButtonSegment(
                value: StationTrack.ascending,
                label: Text('Tor 1 (rosnące)'),
              ),
              ButtonSegment(
                value: StationTrack.descending,
                label: Text('Tor 2 (malejące)'),
              ),
            ],
            selected: {_selectedTrack},
            onSelectionChanged: (s) => setState(() => _selectedTrack = s.first),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _toggleScan,
            icon: Icon(_scanning ? Icons.stop : Icons.bluetooth_searching),
            label: Text(
              _scanning ? 'Zatrzymaj skanowanie' : 'Skanuj pobliskie nadajniki',
            ),
          ),
          const SizedBox(height: 8),
          ...sortedResults.map((r) {
            final advName = r.advertisementData.advName;
            final distanceLabel = beaconDistanceLabel(
              estimateBeaconDistanceMeters(r),
            );
            return Card(
              child: ListTile(
                leading: const Icon(Icons.bluetooth),
                title: Text(advName.isNotEmpty ? advName : '(bez nazwy)'),
                subtitle: Text(
                  '${r.device.remoteId.str} • RSSI ${r.rssi}'
                  '${distanceLabel.isNotEmpty ? ' • $distanceLabel' : ''}',
                ),
                trailing: FilledButton(
                  onPressed: _selectedStation == null ? null : () => _assign(r),
                  child: const Text('Przypisz'),
                ),
              ),
            );
          }),
          const Divider(height: 32),
          Text(
            'Zarejestrowane nadajniki',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          StreamBuilder<List<BeaconRegistryEntry>>(
            stream: _registryStream,
            builder: (context, snapshot) {
              final entries = [...(snapshot.data ?? [])];
              if (entries.isEmpty) {
                return const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text(
                    'Brak zarejestrowanych nadajników',
                    style: TextStyle(color: Colors.grey),
                  ),
                );
              }
              entries.sort((a, b) {
                final lineCompare = a.line.compareTo(b.line);
                if (lineCompare != 0) return lineCompare;
                return stationCodeNumber(
                  a.stationCode,
                ).compareTo(stationCodeNumber(b.stationCode));
              });
              return Column(
                children: entries
                    .map(
                      (e) => Card(
                        child: ListTile(
                          title: Text(
                            '${e.line} • ${e.stationCode} • ${_trackLabel(e.track)}',
                          ),
                          subtitle: Text(
                            '${e.beaconLabel} • zarejestrował: ${e.registeredByName}',
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => _confirmDelete(e),
                          ),
                        ),
                      ),
                    )
                    .toList(),
              );
            },
          ),
        ],
      ),
    );
  }
}
