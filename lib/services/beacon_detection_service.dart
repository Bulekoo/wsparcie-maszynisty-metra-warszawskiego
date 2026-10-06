import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../utils/beacon_absence_tracker.dart';
import '../utils/beacon_matching.dart';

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

  Future<void> start({
    required String matchIdentifier,
    required void Function() onDepartureDetected,
    Duration cooldown = defaultCooldown,
  }) async {
    if (_sub != null) return;
    final tracker = BeaconAbsenceTracker(absence: absenceToConfirmDeparture, cooldown: cooldown);

    _sub = FlutterBluePlus.scanResults.listen(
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
      await FlutterBluePlus.startScan(continuousUpdates: true, removeIfGone: const Duration(seconds: 5));
    }
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
    _ticker?.cancel();
    _ticker = null;
    if (FlutterBluePlus.isScanningNow) {
      unawaited(FlutterBluePlus.stopScan());
    }
  }

  void dispose() => stop();
}
