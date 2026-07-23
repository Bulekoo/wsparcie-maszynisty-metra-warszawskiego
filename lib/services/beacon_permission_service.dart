import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';

/// Zgoda na Bluetooth do skanowania beaconów stacji — tylko natywnie (Web
/// Bluetooth nie działa w Safari/iOS, więc ta funkcja jest niedostępna na
/// webie niezależnie od zgód, patrz [kIsWeb] guard). Prostsze niż
/// MotionPermissionService — bez importu warunkowego, bo nie ma tu wariantu
/// webowego do obsłużenia.
class BeaconPermissionService {
  Future<bool> requestIfNeeded() async {
    if (kIsWeb) return false;
    final statuses = await [
      Permission.bluetooth,
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.locationWhenInUse,
    ].request();
    return statuses.values.every((s) => s.isGranted || s.isLimited);
  }
}
