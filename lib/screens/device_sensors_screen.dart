import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sensors_plus/sensors_plus.dart';

import '../services/device_sensors_service.dart';
import '../services/linear_acceleration_stream.dart';

typedef SensorInventoryLoader = Future<DeviceSensorInventory?> Function();
typedef LiveAccelerationStream = Stream<UserAccelerometerEvent> Function({void Function()? onFallback});

Stream<UserAccelerometerEvent> _defaultLiveStream({void Function()? onFallback}) =>
    linearAccelerationStream(samplingPeriod: SensorInterval.gameInterval, onFallback: onFallback);

/// Co aplikacja widzi z czujników TEGO urządzenia i czy auto-wykrywanie
/// odjazdu ma na czym działać. Dla maszynisty z tabletem bez żyroskopu
/// (Galaxy Tab A) „aplikacja nie widzi czujników" było jedynym objawem —
/// tu widać, czego brakuje, który tryb zostanie użyty, i można sprawdzić
/// na żywo, czy próbki faktycznie przychodzą.
class DeviceSensorsScreen extends StatefulWidget {
  const DeviceSensorsScreen({
    super.key,
    this.loadInventory = DeviceSensorsService.inventory,
    this.liveStream = _defaultLiveStream,
    this.testDuration = const Duration(seconds: 5),
  });

  final SensorInventoryLoader loadInventory;
  final LiveAccelerationStream liveStream;
  final Duration testDuration;

  @override
  State<DeviceSensorsScreen> createState() => _DeviceSensorsScreenState();
}

enum _TestState { idle, running, done }

class _DeviceSensorsScreenState extends State<DeviceSensorsScreen> {
  DeviceSensorInventory? _inventory;
  bool _loading = true;

  _TestState _testState = _TestState.idle;
  StreamSubscription<UserAccelerometerEvent>? _testSub;
  Timer? _testTimer;
  DateTime? _testStartedAt;
  Duration? _testElapsed;
  int _samples = 0;
  double _peak = 0;
  bool _testFallback = false;
  Object? _testError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    DeviceSensorInventory? inventory;
    try {
      inventory = await widget.loadInventory();
    } catch (_) {
      inventory = null;
    }
    if (!mounted) return;
    setState(() {
      _inventory = inventory;
      _loading = false;
    });
  }

  void _startTest() {
    _stopTest();
    setState(() {
      _testState = _TestState.running;
      _testStartedAt = DateTime.now();
      _testElapsed = null;
      _samples = 0;
      _peak = 0;
      _testFallback = false;
      _testError = null;
    });
    _testSub = widget
        .liveStream(
          onFallback: () {
            if (mounted) setState(() => _testFallback = true);
          },
        )
        .listen(
          (e) {
            if (!mounted) return;
            final magnitude = sqrt(e.x * e.x + e.y * e.y + e.z * e.z);
            setState(() {
              _samples++;
              if (magnitude > _peak) _peak = magnitude;
            });
          },
          onError: (Object error) {
            if (!mounted) return;
            setState(() => _testError = error);
            _finishTest();
          },
          cancelOnError: true,
        );
    _testTimer = Timer(widget.testDuration, _finishTest);
  }

  void _finishTest() {
    if (_testState != _TestState.running) return;
    _stopTest();
    final startedAt = _testStartedAt;
    if (!mounted) return;
    setState(() {
      _testState = _TestState.done;
      _testElapsed = startedAt == null ? null : DateTime.now().difference(startedAt);
    });
  }

  void _stopTest() {
    _testTimer?.cancel();
    _testTimer = null;
    _testSub?.cancel();
    _testSub = null;
  }

  @override
  void dispose() {
    _stopTest();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Czujniki urządzenia')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                ..._buildInventorySection(context),
                const Divider(height: 32),
                ..._buildLiveTestSection(context),
              ],
            ),
    );
  }

  List<Widget> _buildInventorySection(BuildContext context) {
    final inv = _inventory;
    final theme = Theme.of(context);
    if (inv == null) {
      return [
        Text(
          kIsWeb
              ? 'W przeglądarce lista czujników nie jest dostępna — sprawdź odczyty testem poniżej.'
              : defaultTargetPlatform == TargetPlatform.android
                  ? 'Nie udało się odczytać listy czujników z systemu — sprawdź odczyty testem poniżej.'
                  : 'Lista czujników jest dostępna tylko w aplikacji na Androida — sprawdź odczyty testem poniżej.',
          style: theme.textTheme.bodyMedium,
        ),
      ];
    }

    final (summaryIcon, summaryColor, summaryText) = !inv.hasAccelerometer
        ? (
            Icons.error,
            Colors.red,
            'Auto-wykrywanie odjazdu NIE zadziała — system nie udostępnia akcelerometru.',
          )
        : inv.prefersRawAccelerometer
            ? (
                Icons.warning_amber,
                Colors.orange,
                'Auto-wykrywanie odjazdu działa w trybie zastępczym: sam akcelerometr '
                    '(bez żyroskopu), z odfiltrowaną grawitacją. Większy szum — zalecana '
                    'kalibracja progu na kilku odjazdach.',
              )
            : (
                Icons.check_circle,
                Colors.green,
                'Auto-wykrywanie odjazdu działa z pełną dokładnością (akcelerometr + żyroskop).',
              );

    return [
      Text(inv.deviceLabel, style: theme.textTheme.titleMedium),
      if (inv.androidRelease != null)
        Text(
          'Android ${inv.androidRelease}${inv.sdkInt != null ? ' (API ${inv.sdkInt})' : ''}',
          style: theme.textTheme.bodySmall?.copyWith(color: Colors.grey),
        ),
      const SizedBox(height: 12),
      Card(
        child: ListTile(
          leading: Icon(summaryIcon, color: summaryColor),
          title: Text(summaryText),
        ),
      ),
      const SizedBox(height: 8),
      _SensorRow(
        label: 'Akcelerometr',
        present: inv.hasAccelerometer,
        note: 'wymagany do auto-wykrywania odjazdu',
      ),
      _SensorRow(
        label: 'Żyroskop',
        present: inv.hasGyroscope,
        note: inv.hasGyroscope ? null : 'bez niego działa tryb zastępczy',
      ),
      _SensorRow(
        label: 'Przyspieszenie liniowe',
        present: inv.hasLinearAcceleration,
        status: inv.hasLinearAcceleration && inv.prefersRawAccelerometer ? 'pomijane' : null,
        note: inv.hasLinearAcceleration && inv.prefersRawAccelerometer
            ? 'zgłaszane bez żyroskopu (przybliżenie producenta) — aplikacja liczy je sama z akcelerometru'
            : inv.hasLinearAcceleration
                ? null
                : 'aplikacja liczy je sama z akcelerometru',
      ),
      _SensorRow(
        label: 'Magnetometr (kompas)',
        present: inv.hasMagnetometer,
        note: inv.hasMagnetometer ? null : 'potrzebny tylko na ekranie testu geometrii linii',
      ),
      const SizedBox(height: 8),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text('Wszystkie czujniki (${inv.sensors.length})'),
        children: [
          for (final s in inv.sensors)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(s.name.isNotEmpty ? s.name : s.stringType),
              subtitle: Text(
                [
                  if (s.stringType.isNotEmpty) s.stringType else 'typ ${s.type}',
                  if (s.vendor.isNotEmpty) s.vendor,
                  if (s.isWakeUp) 'wake-up',
                ].join(' · '),
              ),
            ),
        ],
      ),
    ];
  }

  List<Widget> _buildLiveTestSection(BuildContext context) {
    final theme = Theme.of(context);
    final seconds = (_testElapsed?.inMilliseconds ?? 0) / 1000;
    final rate = seconds > 0 ? _samples / seconds : 0.0;

    final String? result;
    final Color resultColor;
    if (_testState != _TestState.done) {
      result = null;
      resultColor = Colors.grey;
    } else if (_testError != null) {
      result = 'Błąd czujnika: $_testError';
      resultColor = Colors.red;
    } else if (_samples == 0) {
      result = 'Brak próbek — czujnik nie odpowiada. Auto-wykrywanie odjazdu nie zadziała.';
      resultColor = Colors.red;
    } else {
      result = 'Czujnik działa: $_samples próbek (~${rate.toStringAsFixed(0)} Hz), '
          'źródło: ${_testFallback ? 'sam akcelerometr (tryb zastępczy)' : 'czujnik przyspieszenia liniowego'}.';
      resultColor = _testFallback ? Colors.orange : Colors.green;
    }

    return [
      Text('Test odczytów', style: theme.textTheme.titleSmall),
      const SizedBox(height: 4),
      Text(
        'Słucha czujnika ruchu przez ${widget.testDuration.inSeconds} s tym samym torem, '
        'którego używa auto-wykrywanie odjazdu. Aplikacja musi być na pierwszym planie.',
        style: theme.textTheme.bodySmall?.copyWith(color: Colors.grey),
      ),
      const SizedBox(height: 12),
      FilledButton.icon(
        onPressed: _testState == _TestState.running ? null : _startTest,
        icon: const Icon(Icons.sensors),
        label: Text(_testState == _TestState.running ? 'Trwa test…' : 'Sprawdź odczyty'),
      ),
      if (_testState == _TestState.running) ...[
        const SizedBox(height: 12),
        Text('Odebrane próbki: $_samples'),
      ],
      if (_testState != _TestState.idle && _samples > 0) ...[
        const SizedBox(height: 4),
        Text('Największe przyspieszenie: ${_peak.toStringAsFixed(2)} m/s²'),
      ],
      if (result != null) ...[
        const SizedBox(height: 12),
        Text(result, style: TextStyle(color: resultColor)),
      ],
    ];
  }
}

class _SensorRow extends StatelessWidget {
  const _SensorRow({required this.label, required this.present, this.status, this.note});

  final String label;
  final bool present;

  /// Zamiast domyślnego „jest"/„brak" — np. „pomijane".
  final String? status;
  final String? note;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        present ? Icons.check_circle_outline : Icons.cancel_outlined,
        color: present ? Colors.green : Colors.grey,
      ),
      title: Text(label),
      subtitle: note == null ? null : Text(note!),
      trailing: Text(status ?? (present ? 'jest' : 'brak')),
    );
  }
}
