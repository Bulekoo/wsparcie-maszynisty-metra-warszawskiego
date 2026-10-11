import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../utils/beacon_absence_tracker.dart';
import '../utils/beacon_matching.dart';
import 'sensor_recorder_service.dart';

/// Wykrywanie odjazdu po zniknięciu beacona BLE zarejestrowanego dla
/// aktualnej stacji/toru (patrz BeaconRegistryEntry) — pasywne skanowanie,
/// tylko na pierwszym planie, związane z cyklem życia ekranu, dokładnie jak
/// MotionDetectionService dziś (bez prób skanowania w tle). Wykrywa odjazd,
/// gdy zarejestrowany nadajnik był widoczny z wystarczającym RSSI, a potem
/// przez [absenceToConfirmDeparture] nie było ani jednego dobrego odczytu —
/// skład fizycznie odjechał z zasięgu. Decyzję podejmuje zegar
/// ([BeaconAbsenceTracker]), nie liczba emisji strumienia — patrz komentarz
/// tam, dlaczego zliczanie emisji dawało fałszywe odjazdy na pełnym peronie
/// i żadnych w nocy.
class BeaconDetectionService {
  /// Seamy wyłącznie do testów jednostkowych — produkcyjnie zawsze statyczne
  /// FlutterBluePlus (nie da się go podmienić inaczej niż przez wstrzyknięcie
  /// tych dwóch wywołań).
  BeaconDetectionService({
    Stream<List<ScanResult>> Function()? scanResults,
    Future<void> Function()? startScan,
  })  : _scanResults = scanResults ?? _bleScanResults,
        _startScan = startScan ?? _startBleScan;

  final Stream<List<ScanResult>> Function() _scanResults;
  final Future<void> Function() _startScan;

  static Stream<List<ScanResult>> _bleScanResults() => FlutterBluePlus.scanResults;

  static Future<void> _startBleScan() =>
      FlutterBluePlus.startScan(continuousUpdates: true, removeIfGone: const Duration(seconds: 5));

  StreamSubscription<List<ScanResult>>? _sub;
  Timer? _ticker;

  static const _presenceRssiThreshold = -85;

  /// Beacony nadają co ~1 s (w trybie oszczędnym co 2–3 s), a pełen peron
  /// daje pojedyncze zaniki — 8 s to kilka kolejnych nieudanych odbiorów z
  /// rzędu, nie jeden słaby pakiet. Dłużej niż 5 s `removeIfGone` niżej, żeby
  /// zniknięcie z listy skanowania samo w sobie nie decydowało.
  static const Duration absenceToConfirmDeparture = Duration(seconds: 8);
  static const Duration _checkEvery = Duration(seconds: 1);

  /// Domyślny odstęp minimalny między kolejnymi wykryciami, gdy administrator
  /// nie skonfigurował jeszcze czasu przejazdu dla danego szlaku (patrz
  /// SzlakTravelTimeService) — dotychczasowa stała wartość, ten sam domyślny
  /// czas co w MotionDetectionService.
  static const Duration defaultCooldown = Duration(seconds: 20);

  bool get isActive => _sub != null;

  /// Ile instancji aktualnie nasłuchuje — rejestrator czujników nie może
  /// zatrzymać skanu, z którego korzysta wykrywanie odjazdu.
  static int _activeCount = 0;
  static bool get anyActive => _activeCount > 0;

  /// Rzuca dalej błąd uruchomienia skanu (FlutterBluePlus robi `throw` przy
  /// wyłączonym adapterze albo braku uprawnień BLUETOOTH_SCAN/lokalizacji na
  /// Androidzie) — ale dopiero PO zwinięciu subskrypcji i zegara, żeby
  /// [isActive] nie zostało na true przy martwym nasłuchu. Wcześniej wyjątek
  /// wylatywał z nieawaitowanego wywołania, `_sub` zostawał ustawiony, UI
  /// pokazywało zieloną ikonę i "Nasłuchuję…", a kolejne [start] wracały od
  /// razu (bo `_sub != null`) — maszynista z wyłączonym Bluetooth nie dostawał
  /// żadnego sygnału, że nic nie jest wykrywane. Ekran wywołujący łapie ten
  /// wyjątek i pokazuje komunikat.
  Future<void> start({
    required String matchIdentifier,
    required void Function() onDepartureDetected,
    Duration cooldown = defaultCooldown,
  }) async {
    if (_sub != null) return;
    final tracker = BeaconAbsenceTracker(absence: absenceToConfirmDeparture, cooldown: cooldown);

    _activeCount++;
    _sub = _scanResults().listen(
      (results) {
        final present = results.any(
          (r) => r.rssi >= _presenceRssiThreshold && deriveBeaconMatchIdentifier(r) == matchIdentifier,
        );
        if (present) tracker.seen(DateTime.now());
      },
      onError: (_) => stop(),
      cancelOnError: true,
    );
    _ticker = Timer.periodic(_checkEvery, (_) {
      if (tracker.departureAt(DateTime.now())) onDepartureDetected();
    });

    if (!FlutterBluePlus.isScanningNow) {
      try {
        await _startScan();
      } catch (_) {
        stop();
        rethrow;
      }
    }
  }

  void stop() {
    if (_sub != null) _activeCount--;
    _sub?.cancel();
    _sub = null;
    _ticker?.cancel();
    _ticker = null;
    // Rejestrator czujników korzysta z tego samego skanu — nie wyłączamy go
    // pod nim (inaczej każda zmiana przystanku robiła dziurę w nagraniu
    // dokładnie w chwili odjazdu).
    if (FlutterBluePlus.isScanningNow && !SensorRecorderService.instance.isRecording) {
      unawaited(FlutterBluePlus.stopScan());
    }
  }

  void dispose() => stop();
}
