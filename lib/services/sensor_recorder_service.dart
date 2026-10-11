import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/beacon_matching.dart';
import 'beacon_detection_service.dart';
import 'sensor_recording_writer.dart';

/// Stan nagrywania do pokazania w UI.
@immutable
class SensorRecorderStatus {
  const SensorRecorderStatus({
    required this.recordingId,
    required this.startedAt,
    required this.lines,
    required this.uncompressedBytes,
    required this.activeSources,
    required this.problems,
  });

  final String recordingId;
  final DateTime startedAt;
  final int lines;
  final int uncompressedBytes;

  /// Np. „czujniki Androida (23)", „mikrofon (poziom)", „Bluetooth".
  final List<String> activeSources;

  /// Czego nie udało się uruchomić i dlaczego — maszynista ma wiedzieć, że
  /// np. mikrofon nie nagrywa, zanim odda nagranie do analizy.
  final List<String> problems;
}

/// Zapisane nagranie w pamięci telefonu.
@immutable
class SensorRecordingInfo {
  const SensorRecordingInfo({
    required this.id,
    required this.directory,
    required this.sizeBytes,
    required this.segments,
    this.startedAt,
    this.meta = const {},
  });

  final String id;
  final Directory directory;
  final int sizeBytes;
  final int segments;
  final DateTime? startedAt;
  final Map<String, Object?> meta;
}

/// Diagnostyczny rejestrator WSZYSTKICH czujników telefonu przez całą służbę
/// — surowy materiał do zaprojektowania lepszego wykrywania odjazdu ze
/// stacji (patrz tool/analyze_sensor_recording.py). Nie wykrywa niczego sam
/// i nie zmienia działania aplikacji; tylko zapisuje.
///
/// Źródła:
///  - Android: KAŻDY czujnik z SensorManager (natywny kanał, patrz
///    SensorRecorderChannels.kt) — akcelerometr, żyroskop, magnetometr,
///    barometr, światło, zbliżeniowy, wektory obrotu, grawitacja, wersje
///    nieskalibrowane, krokomierz… ile dany model ma. Ruch 25 Hz, reszta
///    10 Hz.
///  - Android: poziom dźwięku z mikrofonu co 100 ms (bez nagrywania audio).
///  - iOS / brak kanału natywnego: 5 czujników z sensors_plus.
///  - Bluetooth LE: każdy widoczny nadajnik (RSSI), identyfikator
///    zahaszowany — liczba urządzeń w pobliżu sama w sobie odróżnia peron
///    od tunelu.
///  - Znaczniki z aplikacji: potwierdzenia odjazdów (ręczne/auto), wybrany
///    przystanek z godziną rozkładową, zadziałanie auto-wykrywania — to
///    „prawda", względem której ocenia się czujniki.
///  - Cykl życia aplikacji (tło/pierwszy plan) — tłumaczy luki w danych.
class SensorRecorderService with WidgetsBindingObserver {
  SensorRecorderService._();
  static final SensorRecorderService instance = SensorRecorderService._();

  static const _enabledKey = 'sensor_recorder_enabled';
  static const _formatVersion = 1;

  static const _methodChannel = MethodChannel('wsparcie/sensor_recorder');
  static const _sensorChannel = EventChannel('wsparcie/sensor_recorder/sensors');
  static const _audioChannel = EventChannel('wsparcie/sensor_recorder/audio');

  final ValueNotifier<SensorRecorderStatus?> status = ValueNotifier(null);

  SensorRecordingWriter? _writer;
  DateTime? _startedAt;
  String? _recordingId;
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _flushTimer;
  Timer? _bleWatchdog;
  final List<String> _sources = [];
  final List<String> _problems = [];
  final Map<String, int> _bleIds = {};
  final Map<String, int> _bleLastWrittenMs = {};
  final Map<String, DateTime> _bleLastSeen = {};
  final Map<String, String> _bleMatchByRemoteId = {};
  DateTime? _bleScanStartedAt;
  Future<void>? _stopping;
  Future<void>? _starting;

  bool get isRecording => _writer != null;
  String? get currentRecordingId => _recordingId;

  static Future<bool> isEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_enabledKey) ?? false;
  }

  static Future<void> setEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, value);
  }

  static bool get isSupported => !kIsWeb;

  static Future<Directory> recordingsRoot() async {
    final docs = await getApplicationDocumentsDirectory();
    return Directory('${docs.path}/sensor_recordings');
  }

  /// Uruchamia nagrywanie (no-op, jeśli już trwa). Zgody (mikrofon,
  /// Bluetooth) pytane są tutaj — wywołuj na początku służby, na postoju,
  /// nigdy w trakcie jazdy.
  Future<void> start({required String shiftId, Map<String, Object?> meta = const {}}) {
    if (!isSupported || (_writer != null && _stopping == null)) return Future.value();
    // Równoległe wywołania (wznowienie służby + włączenie przełącznika)
    // dostają ten sam start, zamiast zakładać dwa nagrania.
    return _starting ??= _startInternal(shiftId, meta).whenComplete(() => _starting = null);
  }

  Future<void> _startInternal(String shiftId, Map<String, Object?> meta) async {
    await _stopping;
    if (_writer != null) return;

    final now = DateTime.now();
    final line = meta['line']?.toString() ?? '';
    final train = meta['trainNumber']?.toString() ?? '';
    final id = [
      DateFormat('yyyyMMdd_HHmmss').format(now),
      if (line.isNotEmpty) line,
      if (train.isNotEmpty) 'poc$train',
    ].join('_').replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '');
    var dir = Directory('${(await recordingsRoot()).path}/$id');
    for (var n = 2; await dir.exists(); n++) {
      dir = Directory('${(await recordingsRoot()).path}/${id}_$n');
    }
    await dir.create(recursive: true);

    _sources.clear();
    _problems.clear();
    _bleIds.clear();
    _bleLastWrittenMs.clear();
    _bleLastSeen.clear();
    _bleMatchByRemoteId.clear();
    _bleScanStartedAt = null;
    _startedAt = now;
    _recordingId = dir.uri.pathSegments.where((p) => p.isNotEmpty).last;

    final nativeSensors = await _listNativeSensors();
    final header = <String, Object?>{
      'format': 'wsparcie-sensor-recording',
      'version': _formatVersion,
      'recordingId': _recordingId,
      'startedAtEpochMs': now.millisecondsSinceEpoch,
      'shiftId': shiftId,
      'platform': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'meta': meta,
      'nativeSensors': nativeSensors,
    };
    header['nativeSensors'] = _jsonSafe(nativeSensors);
    await File('${dir.path}/meta.json').writeAsString(jsonEncode(header));

    final writer = SensorRecordingWriter(directory: dir, header: header);
    _writer = writer;

    if (nativeSensors != null && nativeSensors.isNotEmpty) {
      _startNativeSensors(nativeSensors.length);
    } else {
      _startFallbackSensors();
    }
    // Żadne pojedyncze źródło nie może zatrzymać reszty nagrania.
    try {
      await _startAudio();
    } catch (e) {
      _problem('mikrofon: $e');
    }
    try {
      await _startBle();
    } catch (e) {
      _problem('Bluetooth: $e');
    }

    WidgetsBinding.instance.addObserver(this);
    _flushTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      unawaited(writer.flush().catchError((Object e) => _problem('zapis: $e')));
      _publishStatus();
    });
    mark('recording_started', {'shiftId': shiftId, ...meta});
    _publishStatus();
  }

  Future<void> stop() {
    return _stopping ??= _stopInternal().whenComplete(() => _stopping = null);
  }

  Future<void> _stopInternal() async {
    try {
      await _starting;
    } catch (_) {}
    final writer = _writer;
    if (writer == null) return;
    mark('recording_stopped');
    WidgetsBinding.instance.removeObserver(this);
    _flushTimer?.cancel();
    _flushTimer = null;
    _bleWatchdog?.cancel();
    _bleWatchdog = null;
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    // Także skan, który zaczęło wykrywanie po beaconach: jego stop() pod
    // trwającym nagraniem celowo go nie wyłączał, więc teraz to nasza rola.
    if (FlutterBluePlus.isScanningNow && !BeaconDetectionService.anyActive) {
      unawaited(FlutterBluePlus.stopScan().catchError((Object _) {}));
    }
    _writer = null;
    try {
      await writer.close();
      final metaFile = File('${writer.directory.path}/meta.json');
      final meta = jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
      meta['endedAtEpochMs'] = DateTime.now().millisecondsSinceEpoch;
      meta['lines'] = writer.lines;
      meta['segments'] = writer.segmentCount;
      meta['sources'] = List<String>.of(_sources);
      meta['problems'] = List<String>.of(_problems);
      await metaFile.writeAsString(jsonEncode(meta));
    } catch (_) {
      // Najlepszego wysiłku — segmenty i tak są już na dysku.
    }
    _recordingId = null;
    _startedAt = null;
    status.value = null;
  }

  /// Znacznik zdarzenia z aplikacji (np. potwierdzenie odjazdu). Bezpieczny
  /// do wołania zawsze — gdy nic się nie nagrywa, nic nie robi.
  void mark(String kind, [Map<String, Object?> data = const {}]) {
    final writer = _writer;
    if (writer == null) return;
    try {
      writer.writeLine(
        '${_t(DateTime.now().millisecondsSinceEpoch.toDouble())},m,$kind,${jsonEncode(_jsonSafe(data))}',
      );
    } catch (_) {
      // Znacznik diagnostyczny nigdy nie może przerwać potwierdzania odjazdu.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _writer?.writeLine('${_t(DateTime.now().millisecondsSinceEpoch.toDouble())},life,${state.name}');
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      // Domykamy segment (stopka gzip) — jeśli system zabije aplikację w
      // tle, wszystko do tej chwili da się odczytać.
      unawaited(_writer?.sealSegment());
    }
  }

  String _t(double epochMs) =>
      compactNumber(epochMs - _startedAt!.millisecondsSinceEpoch, fractionDigits: 1);

  void _problem(String message) {
    if (!_problems.contains(message)) _problems.add(message);
  }

  void _publishStatus() {
    final writer = _writer;
    if (writer == null || _startedAt == null || _recordingId == null) return;
    status.value = SensorRecorderStatus(
      recordingId: _recordingId!,
      startedAt: _startedAt!,
      lines: writer.lines,
      uncompressedBytes: writer.uncompressedBytes,
      activeSources: List.unmodifiable(_sources),
      problems: List.unmodifiable(_problems),
    );
  }

  // --- czujniki ---

  Future<List<Map<String, Object?>>?> _listNativeSensors() async {
    if (defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      final list = await _methodChannel.invokeListMethod<Object?>('listSensors');
      return list
          ?.whereType<Map<Object?, Object?>>()
          .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
          .toList();
    } catch (_) {
      return null;
    }
  }

  void _startNativeSensors(int sensorCount) {
    _sources.add('czujniki Androida ($sensorCount)');
    _subs.add(
      _sensorChannel.receiveBroadcastStream({'fastPeriodMs': 40, 'slowPeriodMs': 100}).listen(
        (event) {
          final writer = _writer;
          if (writer == null) return;
          if (event is Map) {
            final registered = event['registered'];
            if (registered is List) {
              mark('native_sensors_registered', {'registered': registered});
              final failed = registered.where((r) => r != true).length;
              if (failed > 0) _problem('$failed czujników Androida odmówiło rejestracji');
            }
            return;
          }
          if (event is! List) return;
          for (final row in event) {
            if (row is! List || row.length < 2) continue;
            final values = row.cast<num>();
            final b = StringBuffer()
              ..write(_t(values[1].toDouble()))
              ..write(',s,')
              ..write(values[0].toInt());
            for (var i = 2; i < values.length; i++) {
              b
                ..write(',')
                ..write(compactNumber(values[i].toDouble(), fractionDigits: 5));
            }
            writer.writeLine(b.toString());
          }
        },
        onError: (Object e) => _problem('czujniki Androida: $e'),
      ),
    );
  }

  void _startFallbackSensors() {
    void add<T>(String code, String label, Stream<T> stream, List<double> Function(T) values) {
      _subs.add(
        stream.listen(
          (e) {
            final writer = _writer;
            if (writer == null) return;
            final v = values(e).map((x) => compactNumber(x, fractionDigits: 5)).join(',');
            writer.writeLine('${_t(DateTime.now().millisecondsSinceEpoch.toDouble())},$code,$v');
          },
          onError: (Object _) => _problem('$label: brak w tym telefonie'),
          cancelOnError: true,
        ),
      );
      _sources.add(label);
    }

    // gameInterval, nie wolniej: w sensors_plus okres jest globalny dla typu
    // czujnika, a auto-wykrywanie odjazdu i kompas słuchają z tą częstością.
    add('acc', 'akcelerometr', accelerometerEventStream(samplingPeriod: SensorInterval.gameInterval), (e) => [e.x, e.y, e.z]);
    add('lin', 'przyspieszenie liniowe', userAccelerometerEventStream(samplingPeriod: SensorInterval.gameInterval), (e) => [e.x, e.y, e.z]);
    add('gyr', 'żyroskop', gyroscopeEventStream(samplingPeriod: SensorInterval.gameInterval), (e) => [e.x, e.y, e.z]);
    add('mag', 'magnetometr', magnetometerEventStream(samplingPeriod: const Duration(milliseconds: 100)), (e) => [e.x, e.y, e.z]);
    add('bar', 'barometr', barometerEventStream(samplingPeriod: const Duration(milliseconds: 100)), (e) => [e.pressure]);
  }

  // --- mikrofon ---

  Future<void> _startAudio() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    final PermissionStatus granted;
    try {
      granted = await Permission.microphone.request();
    } catch (e) {
      _problem('mikrofon: $e');
      return;
    }
    if (!granted.isGranted) {
      _problem('mikrofon: brak zgody');
      return;
    }
    _sources.add('mikrofon (sam poziom dźwięku)');
    _subs.add(
      _audioChannel.receiveBroadcastStream().listen(
        (event) {
          final writer = _writer;
          if (writer == null || event is! List || event.length < 6) return;
          final v = event.cast<num>();
          writer.writeLine(
            '${_t(v[0].toDouble())},au,${[for (var i = 1; i < v.length; i++) compactNumber(v[i].toDouble(), fractionDigits: 2)].join(',')}',
          );
        },
        onError: (Object e) => _problem('mikrofon: $e'),
      ),
    );
  }

  // --- Bluetooth ---

  Future<bool> _bluetoothPermitted() async {
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      return (await Permission.bluetooth.request()).isGranted;
    }
    final statuses = await [Permission.bluetoothScan, Permission.bluetoothConnect].request();
    return statuses.values.every((s) => s.isGranted || s.isLimited);
  }

  Future<void> _startBle() async {
    try {
      if (!await FlutterBluePlus.isSupported) {
        _problem('Bluetooth: brak w tym telefonie');
        return;
      }
      if (!await _bluetoothPermitted()) {
        _problem('Bluetooth: brak zgody');
        return;
      }
    } catch (e) {
      _problem('Bluetooth: $e');
      return;
    }
    _sources.add('Bluetooth (wszystkie nadajniki w pobliżu)');
    _subs.add(
      // onScanResults, nie scanResults — ten drugi odtwarza przy subskrypcji
      // listę z poprzedniego skanu (wpisy sprzed startu nagrania).
      FlutterBluePlus.onScanResults.listen(_onScanResults, onError: (Object e) => _problem('Bluetooth: $e')),
    );
    await _ensureScanning();
    _bleWatchdog = Timer.periodic(const Duration(seconds: 10), (_) {
      unawaited(_ensureScanning());
      _pruneBle();
    });
  }

  /// Zapomina urządzenia niewidziane od minuty — telefony pasażerów
  /// zmieniają adresy, bez tego mapy rosłyby przez całą służbę.
  void _pruneBle() {
    final cutoff = DateTime.now().subtract(const Duration(minutes: 1));
    _bleLastSeen.removeWhere((remoteId, seen) {
      final stale = seen.isBefore(cutoff);
      if (stale) _bleMatchByRemoteId.remove(remoteId);
      return stale;
    });
    _bleLastWrittenMs.removeWhere((_, ms) => ms < cutoff.millisecondsSinceEpoch);
  }

  Future<void> _ensureScanning() async {
    if (_writer == null) return;
    // Android po ~30 min przełącza nieprzefiltrowany skan w tryb
    // „oportunistyczny" (prawie bez wyników) — co 25 min zaczynamy od nowa,
    // o ile skan jest nasz (nie przerywamy wykrywania odjazdu po beaconach).
    if (FlutterBluePlus.isScanningNow) _bleScanStartedAt ??= DateTime.now();
    final started = _bleScanStartedAt;
    if (FlutterBluePlus.isScanningNow &&
        !BeaconDetectionService.anyActive &&
        started != null &&
        DateTime.now().difference(started) > const Duration(minutes: 25)) {
      try {
        await FlutterBluePlus.stopScan();
      } catch (_) {}
    }
    if (FlutterBluePlus.isScanningNow) return;
    try {
      // adapterStateNow zostaje "unknown", dopóki ktoś nie posłucha
      // strumienia adapterState — stąd czekanie na pierwszy konkretny stan.
      final state = await FlutterBluePlus.adapterState
          .firstWhere((s) => s != BluetoothAdapterState.unknown)
          .timeout(const Duration(seconds: 3), onTimeout: () => BluetoothAdapterState.unknown);
      if (state != BluetoothAdapterState.on) {
        _problem('Bluetooth: wyłączony');
        return;
      }
      await FlutterBluePlus.startScan(continuousUpdates: true, removeIfGone: const Duration(seconds: 5));
      _bleScanStartedAt = DateTime.now();
      _problems.remove('Bluetooth: wyłączony');
    } catch (e) {
      _problem('Bluetooth: $e');
    }
  }

  void _onScanResults(List<ScanResult> results) {
    final writer = _writer;
    if (writer == null) return;
    final startedAt = _startedAt;
    for (final r in results) {
      // continuousUpdates = cała lista przy KAŻDYM ogłoszeniu — tanio
      // odsiewamy niezmienione wpisy po remoteId + czasie, zanim cokolwiek
      // policzymy.
      final remoteId = r.device.remoteId.str;
      final last = _bleLastSeen[remoteId];
      if (last != null && !r.timeStamp.isAfter(last)) continue;
      if (startedAt != null && r.timeStamp.isBefore(startedAt)) continue;
      _bleLastSeen[remoteId] = r.timeStamp;
      final match = _bleMatchByRemoteId[remoteId] ??= deriveBeaconMatchIdentifier(r);
      final tMs = r.timeStamp.millisecondsSinceEpoch;
      final lastWritten = _bleLastWrittenMs[match];
      if (lastWritten != null && tMs - lastWritten < 1000) continue;
      _bleLastWrittenMs[match] = tMs;

      var id = _bleIds[match];
      if (id == null) {
        id = _bleIds.length + 1;
        _bleIds[match] = id;
        // Bez surowego identyfikatora (urządzenia pasażerów) — tylko hash,
        // ten sam, który da się policzyć z rejestru beaconów stacji.
        mark('ble_device', {
          'id': id,
          'hash': fnv1a64Hex(match),
          'kind': match.split(':').first,
          'manufacturerIds': r.advertisementData.manufacturerData.keys.toList(),
          'connectable': r.advertisementData.connectable,
        });
      }
      writer.writeLine('${_t(tMs.toDouble())},ble,$id,${r.rssi},${r.advertisementData.txPowerLevel ?? ''}');
    }
  }

  // --- zapisane nagrania ---

  Future<List<SensorRecordingInfo>> listRecordings() async {
    if (!isSupported) return const [];
    final root = await recordingsRoot();
    if (!await root.exists()) return const [];
    final result = <SensorRecordingInfo>[];
    await for (final entity in root.list()) {
      if (entity is! Directory) continue;
      var size = 0;
      var segments = 0;
      await for (final f in entity.list()) {
        if (f is File) {
          size += await f.length();
          if (f.path.endsWith('.csv.gz')) segments++;
        }
      }
      Map<String, Object?> meta = const {};
      DateTime? startedAt;
      try {
        meta = (jsonDecode(await File('${entity.path}/meta.json').readAsString()) as Map).cast<String, Object?>();
        final ms = meta['startedAtEpochMs'];
        if (ms is int) startedAt = DateTime.fromMillisecondsSinceEpoch(ms);
      } catch (_) {}
      result.add(
        SensorRecordingInfo(
          id: entity.uri.pathSegments.where((s) => s.isNotEmpty).last,
          directory: entity,
          sizeBytes: size,
          segments: segments,
          startedAt: startedAt,
          meta: meta,
        ),
      );
    }
    result.sort((a, b) => b.id.compareTo(a.id));
    return result;
  }

  /// Pakuje nagranie w jeden plik .zip do udostępnienia (segmenty są już
  /// skompresowane, więc tylko „przechowujemy" je w zipie).
  Future<File> exportZip(SensorRecordingInfo recording) async {
    final tmp = await getTemporaryDirectory();
    final zipPath = '${tmp.path}/czujniki_${recording.id}.zip';
    final encoder = ZipFileEncoder();
    encoder.create(zipPath);
    final files = recording.directory.listSync().whereType<File>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final f in files) {
      await encoder.addFile(f, f.uri.pathSegments.last, ZipFileEncoder.STORE);
    }
    await encoder.close();
    return File(zipPath);
  }

  Future<void> delete(SensorRecordingInfo recording) async {
    if (recording.id == _recordingId) return;
    await recording.directory.delete(recursive: true);
  }
}

/// 64-bitowy FNV-1a jako hex — stabilny, bez zależności; ten sam algorytm
/// jest w tool/analyze_sensor_recording.py.
String fnv1a64Hex(String input) {
  // Arytmetyka na dwóch 32-bitowych połówkach — działa identycznie także
  // tam, gdzie int nie ma pełnych 64 bitów.
  var hi = 0xcbf29ce4;
  var lo = 0x84222325;
  for (final byte in utf8.encode(input)) {
    lo ^= byte;
    // mnożenie przez prime 0x00000100_000001b3
    final loTimesLow = lo * 0x1b3;
    final newLo = loTimesLow & 0xffffffff;
    final carry = (loTimesLow - newLo) ~/ 0x100000000;
    final newHi = (hi * 0x1b3 + (lo << 8) + carry) & 0xffffffff;
    hi = newHi;
    lo = newLo;
  }
  return hi.toRadixString(16).padLeft(8, '0') + lo.toRadixString(16).padLeft(8, '0');
}

/// JSON bez NaN/nieskończoności i bez typów spoza JSON (zamieniane na tekst)
/// — nagłówek i znaczniki nie mogą wywrócić nagrywania.
Object? _jsonSafe(Object? value) {
  if (value is double) return value.isFinite ? value : null;
  if (value == null || value is num || value is bool || value is String) return value;
  if (value is Map) return value.map((k, v) => MapEntry(k.toString(), _jsonSafe(v)));
  if (value is Iterable) return value.map(_jsonSafe).toList();
  return value.toString();
}
