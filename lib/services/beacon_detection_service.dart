import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../utils/beacon_matching.dart';

/// Wykrywanie odjazdu po zniknięciu beacona BLE zarejestrowanego dla
/// aktualnej stacji/toru (patrz BeaconRegistryEntry) — pasywne skanowanie,
/// tylko na pierwszym planie, związane z cyklem życia ekranu, dokładnie jak
/// MotionDetectionService dziś (bez prób skanowania w tle). Wykrywa odjazd,
/// gdy zarejestrowany nadajnik był widoczny z wystarczającym RSSI, a potem
/// zniknął (albo zasłabł) na kilka kolejnych skanów z rzędu — skład
/// fizycznie odjechał z zasięgu.
class BeaconDetectionService {
  StreamSubscription<List<ScanResult>>? _sub;
  bool _wasPresentOnce = false;
  int _consecutiveMisses = 0;
  DateTime? _lastTrigger;
  Duration _cooldown = defaultCooldown;

  static const _presenceRssiThreshold = -85;
  static const _missesToConfirmDeparture = 3;

  /// Domyślny odstęp minimalny między kolejnymi wykryciami, gdy administrator
  /// nie skonfigurował jeszcze czasu przejazdu dla danego szlaku (patrz
  /// SzlakTravelTimeService) — dotychczasowa stała wartość, ten sam domyślny
  /// czas co w MotionDetectionService.
  static const Duration defaultCooldown = Duration(seconds: 20);

  bool get isActive => _sub != null;

  Future<void> start({
    required String matchIdentifier,
    required void Function() onDepartureDetected,
    Duration cooldown = defaultCooldown,
  }) async {
    if (_sub != null) return;
    _wasPresentOnce = false;
    _consecutiveMisses = 0;
    _cooldown = cooldown;

    _sub = FlutterBluePlus.scanResults.listen(
      (results) {
        final match = results.where((r) => deriveBeaconMatchIdentifier(r) == matchIdentifier);
        final present = match.isNotEmpty && match.any((r) => r.rssi >= _presenceRssiThreshold);

        if (present) {
          _wasPresentOnce = true;
          _consecutiveMisses = 0;
          return;
        }

        if (!_wasPresentOnce) return;
        _consecutiveMisses++;
        if (_consecutiveMisses < _missesToConfirmDeparture) return;

        final now = DateTime.now();
        if (_lastTrigger != null && now.difference(_lastTrigger!) < _cooldown) return;
        _lastTrigger = now;
        _wasPresentOnce = false;
        _consecutiveMisses = 0;
        onDepartureDetected();
      },
      onError: (_) => stop(),
      cancelOnError: true,
    );

    if (!FlutterBluePlus.isScanningNow) {
      await FlutterBluePlus.startScan(continuousUpdates: true, removeIfGone: const Duration(seconds: 5));
    }
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
    if (FlutterBluePlus.isScanningNow) {
      unawaited(FlutterBluePlus.stopScan());
    }
  }

  void dispose() => stop();
}
