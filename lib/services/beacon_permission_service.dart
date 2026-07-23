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

    if (defaultTargetPlatform == TargetPlatform.iOS) {
      // Na iOS TYLKO Permission.bluetooth ma realną implementację
      // (CoreBluetooth, sterowane przez NSBluetoothAlwaysUsageDescription).
      // Permission.bluetoothScan/bluetoothConnect to pojęcia specyficzne dla
      // Androida 12+ bez odpowiednika w CoreBluetooth — permission_handler
      // na iOS zwraca dla nich zawsze "permanently denied", NIEZALEŻNIE od
      // tego, czy użytkownik zgodził się w prawdziwym systemowym oknie.
      // Wcześniej wymagaliśmy ich wszystkich razem, więc sprawdzenie nigdy
      // nie mogło się powieść na iOS mimo realnie udzielonej zgody.
      final status = await Permission.bluetooth.request();
      return status.isGranted || status.isLimited;
    }

    // Android: BLUETOOTH_SCAN/BLUETOOTH_CONNECT (Android 12+) to realne
    // uprawnienia runtime i to one tu się liczą. Lokalizacja best-effort —
    // potrzebna tylko na starszym Androidzie (<12), żeby OS w ogóle
    // przepuścił wyniki skanu BLE; nie blokujemy na jej braku.
    final requiredStatuses = await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
    ].request();
    await Permission.locationWhenInUse.request();

    return requiredStatuses.values.every((s) => s.isGranted || s.isLimited);
  }
}
