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

    final requiredStatuses = await [
      Permission.bluetooth,
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
    ].request();

    // Starszy Android (<12, bez osobnych BLUETOOTH_SCAN/CONNECT) potrzebuje
    // też lokalizacji, żeby system w ogóle przepuścił wyniki skanu BLE — na
    // nowszym Androidzie (BLUETOOTH_SCAN z neverForLocation) i na iOS
    // (CoreBluetooth) w ogóle tego nie wymaga. Prosimy o nią best-effort na
    // Androidzie i NIE blokujemy na jej braku — a na iOS w ogóle nie prosimy,
    // bo bez klucza NSLocationWhenInUseUsageDescription w Info.plist system
    // odmawia natychmiast, nawet nie pokazując promptu, co wcześniej
    // skutkowało fałszywym "brak zgody na Bluetooth" mimo realnie udzielonej
    // zgody na sam Bluetooth.
    if (defaultTargetPlatform == TargetPlatform.android) {
      await Permission.locationWhenInUse.request();
    }

    return requiredStatuses.values.every((s) => s.isGranted || s.isLimited);
  }
}
