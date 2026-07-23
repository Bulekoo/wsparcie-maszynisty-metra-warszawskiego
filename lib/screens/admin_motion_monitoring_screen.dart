import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:provider/provider.dart';
import 'package:sensors_plus/sensors_plus.dart';

import '../models/motion_detection_event.dart';
import '../providers/schedule_provider.dart';
import '../services/beacon_permission_service.dart';
import '../services/motion_detection_event_sync_service.dart';
import '../services/motion_settings_service.dart';
import '../utils/beacon_matching.dart';

/// Kafelek administratora do wglądu w eksperymentalne auto-wykrywanie
/// odjazdu: historia zdarzeń zebranych od wszystkich maszynistów (do oceny
/// skuteczności/strojenia progów) i podgląd na żywo surowych odczytów
/// czujnika (do debugowania na miejscu, np. jadąc w kabinie). Sekcja BLE w
/// zakładce "Na żywo" dochodzi razem z funkcją beaconów.
class AdminMotionMonitoringScreen extends StatelessWidget {
  const AdminMotionMonitoringScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Monitoring auto-wykrywania odjazdu'),
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Historia'),
              Tab(text: 'Na żywo'),
            ],
          ),
        ),
        body: const TabBarView(children: [_HistoryTab(), _LiveTab()]),
      ),
    );
  }
}

class _HistoryTab extends StatefulWidget {
  const _HistoryTab();

  @override
  State<_HistoryTab> createState() => _HistoryTabState();
}

class _HistoryTabState extends State<_HistoryTab> {
  final _sync = MotionDetectionEventSyncService();
  String? _filterLine;

  @override
  Widget build(BuildContext context) {
    final lines = context.watch<ScheduleProvider>().lines;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Wrap(
            spacing: 8,
            children: [
              ChoiceChip(
                label: const Text('Wszystkie linie'),
                selected: _filterLine == null,
                onSelected: (_) => setState(() => _filterLine = null),
              ),
              ...lines.map(
                (l) => ChoiceChip(
                  label: Text(l.name),
                  selected: _filterLine == l.name,
                  onSelected: (_) => setState(() => _filterLine = l.name),
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: StreamBuilder<List<MotionDetectionEvent>>(
            stream: _sync.watchRecent(line: _filterLine),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              final events = snapshot.data ?? [];
              if (events.isEmpty) {
                return const Center(
                  child: Text('Brak zarejestrowanych auto-wykryć'),
                );
              }
              return ListView.builder(
                itemCount: events.length,
                itemBuilder: (context, index) =>
                    _EventTile(event: events[index]),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _EventTile extends StatelessWidget {
  final MotionDetectionEvent event;

  const _EventTile({required this.event});

  Color _colorForDelta(int delta) {
    final absDelta = delta.abs();
    if (absDelta <= 30) return Colors.green;
    if (delta < 0) return Colors.lightBlue;
    if (absDelta <= 300) return Colors.orange;
    return Colors.red;
  }

  String _deltaLabel(int delta) {
    if (delta.abs() <= 30) return 'PUNKTUALNIE';
    final mins = delta.abs() ~/ 60;
    final secs = delta.abs() % 60;
    final sign = delta > 0 ? '+' : '-';
    return '$sign${mins}m${secs.toString().padLeft(2, '0')}s';
  }

  String _timeLabel(int seconds) {
    String two(int v) => v.toString().padLeft(2, '0');
    final h = (seconds ~/ 3600) % 24;
    final m = (seconds ~/ 60) % 60;
    final s = seconds % 60;
    return '${two(h)}:${two(m)}:${two(s)}';
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(
        event.method == 'ble' ? Icons.bluetooth : Icons.vibration,
        color: Colors.deepPurple,
      ),
      title: Text('${event.line} • ${event.stationName}'),
      subtitle: Text(
        'Obieg ${event.obiegNumber}${event.isNight ? ' 🌙' : ''} • '
        '${event.reporterName} • ${_timeLabel(event.detectedAtSeconds)}',
      ),
      trailing: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            _deltaLabel(event.deltaSeconds),
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: _colorForDelta(event.deltaSeconds),
            ),
          ),
          if (event.wasLaterCorrected)
            const Text(
              'poprawione ręcznie',
              style: TextStyle(fontSize: 10, color: Colors.orange),
            ),
        ],
      ),
      onTap: () => showModalBottomSheet(
        context: context,
        builder: (_) => Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Parametry wykrycia (${event.method})',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              for (final entry in event.params.entries)
                Text('${entry.key}: ${entry.value}'),
            ],
          ),
        ),
      ),
    );
  }
}

class _LiveTab extends StatefulWidget {
  const _LiveTab();

  @override
  State<_LiveTab> createState() => _LiveTabState();
}

class _LiveTabState extends State<_LiveTab> {
  final _motionSettings = MotionSettingsService();
  StreamSubscription<UserAccelerometerEvent>? _sub;
  UserAccelerometerEvent? _last;
  bool _running = false;
  double _sensitivity = MotionSettingsService.defaultSensitivity;
  MotionAxis _axis = MotionSettingsService.defaultAxis;
  bool _axisInverted = false;

  Future<void> _toggle() async {
    if (_running) {
      await _sub?.cancel();
      _sub = null;
      setState(() => _running = false);
      return;
    }
    _sensitivity = await _motionSettings.getSensitivity();
    _axis = await _motionSettings.getAxis();
    _axisInverted = await _motionSettings.getAxisInverted();
    if (!mounted) return;
    _sub =
        userAccelerometerEventStream(
          samplingPeriod: SensorInterval.gameInterval,
        ).listen((event) {
          if (mounted) setState(() => _last = event);
        });
    setState(() => _running = true);
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  double? get _signedAxisValue {
    final e = _last;
    if (e == null || _axis == MotionAxis.magnitude) return null;
    final raw = switch (_axis) {
      MotionAxis.x => e.x,
      MotionAxis.y => e.y,
      MotionAxis.z => e.z,
      MotionAxis.magnitude => 0.0,
    };
    return _axisInverted ? -raw : raw;
  }

  @override
  Widget build(BuildContext context) {
    final e = _last;
    final signed = _signedAxisValue;
    final aboveThreshold = signed != null && signed >= _sensitivity;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            const Icon(Icons.vibration, color: Colors.deepPurple),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'Akcelerometr (na żywo)',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            Switch(value: _running, onChanged: (_) => _toggle()),
          ],
        ),
        const SizedBox(height: 8),
        if (!_running)
          const Text(
            'Włącz, żeby zobaczyć aktualne odczyty czujnika.',
            style: TextStyle(color: Colors.grey),
          )
        else if (e == null)
          const Text(
            'Czekam na pierwszą próbkę...',
            style: TextStyle(color: Colors.grey),
          )
        else ...[
          _ReadoutRow(label: 'X', value: e.x),
          _ReadoutRow(label: 'Y', value: e.y),
          _ReadoutRow(label: 'Z', value: e.z),
          const Divider(),
          Text(
            'Skonfigurowana oś: ${_axis.label}${_axisInverted ? ' (odwrócona)' : ''}',
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
          Text(
            'Próg czułości: ${_sensitivity.toStringAsFixed(2)} m/s²',
            style: const TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 8),
          if (signed != null)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: (aboveThreshold ? Colors.green : Colors.grey).withValues(
                  alpha: 0.15,
                ),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: aboveThreshold ? Colors.green : Colors.grey,
                ),
              ),
              child: Text(
                'Wartość ze znakiem na wybranej osi: ${signed.toStringAsFixed(2)} m/s²'
                '${aboveThreshold ? ' — POWYŻEJ PROGU' : ''}',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: aboveThreshold ? Colors.green : null,
                ),
              ),
            )
          else
            const Text(
              'Wybierz konkretną oś (nie "dowolny kierunek") w panelu auto-wykrywania, '
              'żeby zobaczyć tu wartość ze znakiem względem progu.',
              style: TextStyle(fontSize: 12, color: Colors.orange),
            ),
        ],
        const SizedBox(height: 24),
        const Divider(),
        const SizedBox(height: 8),
        const _BleLiveSection(),
      ],
    );
  }
}

class _BleLiveSection extends StatefulWidget {
  const _BleLiveSection();

  @override
  State<_BleLiveSection> createState() => _BleLiveSectionState();
}

class _BleLiveSectionState extends State<_BleLiveSection> {
  final _permission = BeaconPermissionService();
  StreamSubscription<List<ScanResult>>? _resultsSub;
  StreamSubscription<bool>? _isScanningSub;
  final Map<String, ScanResult> _resultsByRemoteId = {};
  bool _scanning = false;

  Future<void> _toggle() async {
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
    setState(() => _resultsByRemoteId.clear());
    _isScanningSub ??= FlutterBluePlus.isScanning.listen((scanning) {
      if (mounted) setState(() => _scanning = scanning);
    });
    _resultsSub ??= FlutterBluePlus.scanResults.listen((results) {
      if (!mounted) return;
      setState(() {
        for (final r in results) {
          _resultsByRemoteId[r.device.remoteId.str] = r;
        }
      });
    });
    await FlutterBluePlus.startScan(timeout: const Duration(seconds: 30));
  }

  @override
  void dispose() {
    _resultsSub?.cancel();
    _isScanningSub?.cancel();
    if (!kIsWeb && FlutterBluePlus.isScanningNow) {
      unawaited(FlutterBluePlus.stopScan());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) {
      return const Text(
        'Beacony BLE: niedostępne w wersji przeglądarkowej — Web Bluetooth nie '
        'działa w Safari/iOS. Użyj aplikacji natywnej.',
        style: TextStyle(fontSize: 12, color: Colors.grey),
      );
    }

    final sortedResults = _resultsByRemoteId.values.toList()
      ..sort((a, b) => b.rssi.compareTo(a.rssi));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.bluetooth, color: Colors.deepPurple),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'Beacony BLE (na żywo)',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            Switch(value: _scanning, onChanged: (_) => _toggle()),
          ],
        ),
        const SizedBox(height: 8),
        if (!_scanning && sortedResults.isEmpty)
          const Text(
            'Włącz, żeby zobaczyć pobliskie nadajniki.',
            style: TextStyle(color: Colors.grey),
          )
        else
          ...sortedResults.map((r) {
            final advName = r.advertisementData.advName;
            final matchId = deriveBeaconMatchIdentifier(r);
            final distanceLabel = beaconDistanceLabel(
              estimateBeaconDistanceMeters(r),
            );
            return Card(
              child: ListTile(
                dense: true,
                title: Text(advName.isNotEmpty ? advName : '(bez nazwy)'),
                subtitle: Text(
                  '${r.device.remoteId.str} • RSSI ${r.rssi}'
                  '${distanceLabel.isNotEmpty ? ' • $distanceLabel' : ''}\n$matchId',
                  style: const TextStyle(fontSize: 11),
                ),
                isThreeLine: true,
              ),
            );
          }),
      ],
    );
  }
}

class _ReadoutRow extends StatelessWidget {
  final String label;
  final double value;

  const _ReadoutRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 24,
            child: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          Expanded(
            child: LinearProgressIndicator(
              value: (value.abs() / 2.0).clamp(0.0, 1.0),
              color: value >= 0 ? Colors.blue : Colors.red,
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 60,
            child: Text(value.toStringAsFixed(2), textAlign: TextAlign.right),
          ),
        ],
      ),
    );
  }
}
