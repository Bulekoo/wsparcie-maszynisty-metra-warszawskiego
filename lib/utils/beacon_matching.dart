import 'dart:math';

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
      final hexBytes = manufacturerData[key]!
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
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
bool isRemoteIdFallback(String matchIdentifier) =>
    matchIdentifier.startsWith('remoteId:');

/// Bardzo zgrubna estymata odległości do nadajnika na podstawie RSSI (model
/// tłumienia sygnału) — WYŁĄCZNIE orientacyjna wskazówka "bliżej/dalej" w
/// UI, nie precyzyjny pomiar: na peronie/w tunelu odbicia od ścian, inne
/// urządzenia i orientacja telefonu potrafią łatwo zmienić wynik 2-3x.
/// [measuredPowerAt1m] to RSSI, jakiego nadajnik teoretycznie broadcastuje
/// z odległości 1m — używamy zadeklarowanej przez niego wartości
/// (`txPowerLevel`), jeśli jest dostępna, inaczej typowej dla BLE (-59 dBm).
/// Współczynnik tłumienia 2.5 (zamiast 2.0 dla wolnej przestrzeni) —
/// stacja/tunel to środowisko z przeszkodami.
double? estimateBeaconDistanceMeters(ScanResult result) {
  final rssi = result.rssi;
  if (rssi == 0) return null;
  final measuredPowerAt1m = result.advertisementData.txPowerLevel ?? -59;
  const pathLossExponent = 2.5;
  final ratio = (measuredPowerAt1m - rssi) / (10 * pathLossExponent);
  return pow(10, ratio).toDouble();
}

/// Krótka etykieta do UI, np. "~2.3 m" albo "~14 m" — mniej miejsc po
/// przecinku dla większych odległości, gdzie precyzja i tak jest iluzoryczna.
String beaconDistanceLabel(double? meters) {
  if (meters == null) return '';
  if (meters < 10) return '~${meters.toStringAsFixed(1)} m';
  return '~${meters.round()} m';
}
