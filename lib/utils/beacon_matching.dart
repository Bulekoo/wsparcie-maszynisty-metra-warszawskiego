import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// Identyfikator używany do dopasowania nadajnika BLE — WSPÓLNY dla rejestracji
/// (AdminBeaconRegistrationScreen) i wykrywania w czasie jazdy
/// (BeaconDetectionService), żeby obie strony liczyły identyfikator dokładnie
/// tak samo. Kolejność preferencji: dane producenta (manufacturerData, stałe
/// dla danego nadajnika, niezależne od telefonu skanującego) > nazwa lokalna >
/// (dopiero jako ostatnia deska ratunku) `remoteId` samego urządzenia —
/// niestabilny między różnymi telefonami, zwłaszcza na iOS (patrz
/// BeaconRegistryEntry).
String deriveBeaconMatchIdentifier(ScanResult result) {
  final manufacturerData = result.advertisementData.manufacturerData;
  if (manufacturerData.isNotEmpty) {
    final sortedKeys = manufacturerData.keys.toList()..sort();
    final parts = sortedKeys.map((key) {
      final hexBytes = manufacturerData[key]!.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      return '${key.toRadixString(16).padLeft(4, '0')}:$hexBytes';
    });
    return 'msd:${parts.join(',')}';
  }
  if (result.advertisementData.advName.isNotEmpty) {
    return 'name:${result.advertisementData.advName}';
  }
  return 'remoteId:${result.device.remoteId.str}';
}

/// Czy dany identyfikator wynika z niestabilnego `remoteId` (ostatnia deska
/// ratunku) — do pokazania ostrzeżenia w UI rejestracji.
bool isRemoteIdFallback(String matchIdentifier) => matchIdentifier.startsWith('remoteId:');
