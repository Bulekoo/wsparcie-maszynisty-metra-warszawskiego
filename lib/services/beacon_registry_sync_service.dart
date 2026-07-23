import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/beacon_registry_entry.dart';
import '../utils/station_direction.dart';

/// Rejestr "stacja+tor -> beacon BLE" w Firestore — czyta każdy zatwierdzony
/// użytkownik (do wykrywania odjazdu w czasie jazdy), zapisuje wyłącznie
/// administrator (patrz firestore.rules, AdminBeaconRegistrationScreen).
class BeaconRegistrySyncService {
  BeaconRegistrySyncService({FirebaseFirestore? firestore}) : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  Future<void> upsert(BeaconRegistryEntry entry) {
    return _firestore.collection('beacon_registry').doc(entry.docId).set(entry.toFirestore());
  }

  Future<void> delete(String docId) {
    return _firestore.collection('beacon_registry').doc(docId).delete();
  }

  Stream<List<BeaconRegistryEntry>> watchAll({String? line}) {
    Query<Map<String, dynamic>> query = _firestore.collection('beacon_registry');
    if (line != null) {
      query = query.where('line', isEqualTo: line);
    }
    return query.snapshots().map(
          (snapshot) => snapshot.docs.map((doc) => BeaconRegistryEntry.fromFirestore(doc.data())).toList(),
        );
  }

  /// Jednorazowy odczyt wpisu dla konkretnej stacji/toru — używane w czasie
  /// jazdy przez BeaconDetectionService, żeby ustalić, jakiego identyfikatora
  /// szukać w skanie.
  Future<BeaconRegistryEntry?> getEntry({
    required String line,
    required String stationCode,
    required StationTrack track,
  }) async {
    final doc = await _firestore
        .collection('beacon_registry')
        .doc(BeaconRegistryEntry.docIdFor(line, stationCode, track))
        .get();
    final data = doc.data();
    if (data == null) return null;
    return BeaconRegistryEntry.fromFirestore(data);
  }
}
