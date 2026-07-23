import 'package:cloud_firestore/cloud_firestore.dart';

import '../utils/station_direction.dart';

/// Wpis rejestru "który nadajnik BLE odpowiada tej stacji i temu torowi" —
/// budowany ręcznie przez administratora, który obchodzi stacje (patrz
/// AdminBeaconRegistrationScreen). Nadajniki są cudzą, publiczną
/// infrastrukturą (te same, z których korzysta apka Navigo) — tylko
/// pasywnie nasłuchujemy ich nadawania, nic nie zmieniamy.
///
/// [matchIdentifier] to wartość faktycznie używana przy dopasowaniu w
/// czasie jazdy (patrz BeaconDetectionService) — WYBIERANA przy rejestracji
/// w kolejności: dane producenta > nazwa lokalna > (dopiero jako ostatnia
/// deska ratunku) [remoteId] samego urządzenia. [remoteId] jest zawsze
/// zapisywany osobno, ale nie jest stabilny między różnymi telefonami
/// (zwłaszcza na iOS) — patrz ostrzeżenie w UI rejestracji, gdy
/// [matchIdentifier] musi na niego spaść.
class BeaconRegistryEntry {
  final String line;
  final String stationCode;
  final StationTrack track;
  final String matchIdentifier;
  final String beaconLabel;
  final String remoteId;
  final int? rssiAtRegistration;
  final DateTime registeredAt;
  final String registeredByUid;
  final String registeredByName;

  BeaconRegistryEntry({
    required this.line,
    required this.stationCode,
    required this.track,
    required this.matchIdentifier,
    required this.beaconLabel,
    required this.remoteId,
    required this.rssiAtRegistration,
    required this.registeredAt,
    required this.registeredByUid,
    required this.registeredByName,
  });

  static String docIdFor(String line, String stationCode, StationTrack track) =>
      '${line}_${stationCode}_${track.name}';

  String get docId => docIdFor(line, stationCode, track);

  Map<String, dynamic> toFirestore() => {
        'line': line,
        'stationCode': stationCode,
        'track': track.name,
        'matchIdentifier': matchIdentifier,
        'beaconLabel': beaconLabel,
        'remoteId': remoteId,
        'rssiAtRegistration': rssiAtRegistration,
        'registeredAt': Timestamp.fromDate(registeredAt),
        'registeredByUid': registeredByUid,
        'registeredByName': registeredByName,
      };

  factory BeaconRegistryEntry.fromFirestore(Map<String, dynamic> data) => BeaconRegistryEntry(
        line: data['line'] as String,
        stationCode: data['stationCode'] as String,
        track: StationTrack.values.firstWhere(
          (t) => t.name == data['track'],
          orElse: () => StationTrack.ascending,
        ),
        matchIdentifier: data['matchIdentifier'] as String,
        beaconLabel: data['beaconLabel'] as String? ?? '',
        remoteId: data['remoteId'] as String? ?? '',
        rssiAtRegistration: data['rssiAtRegistration'] as int?,
        registeredAt: (data['registeredAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
        registeredByUid: data['registeredByUid'] as String? ?? '',
        registeredByName: data['registeredByName'] as String? ?? '',
      );
}
