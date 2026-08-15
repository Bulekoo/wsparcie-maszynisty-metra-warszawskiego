import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/line_reference_profile.dart';

/// Rejestr "odcinek (linia+kierunek) -> profil wzorcowy" w Firestore — czyta
/// każdy zatwierdzony użytkownik (do 3. metody auto-wykrywania w czasie
/// jazdy), zapisuje wyłącznie administrator (patrz firestore.rules,
/// ReferenceProfilePromotionScreen).
class LineReferenceProfileSyncService {
  LineReferenceProfileSyncService({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  Future<void> upsert(LineReferenceProfile profile) {
    return _firestore.collection('line_reference_profiles').doc(profile.docId).set(profile.toFirestore());
  }

  Future<void> delete(String docId) {
    return _firestore.collection('line_reference_profiles').doc(docId).delete();
  }

  Stream<List<LineReferenceProfile>> watchAll({String? line}) {
    Query<Map<String, dynamic>> query = _firestore.collection('line_reference_profiles');
    if (line != null) {
      query = query.where('line', isEqualTo: line);
    }
    return query.snapshots().map(
          (snapshot) => snapshot.docs.map((doc) => LineReferenceProfile.fromFirestore(doc.data())).toList(),
        );
  }

  /// Jednorazowy odczyt profilu dla konkretnego odcinka — używane w czasie
  /// jazdy przez PunctualityClockScreen (patrz _resolveCooldown), żeby
  /// ustalić precyzyjny czas przejazdu i moment startu strefy hamowania.
  Future<LineReferenceProfile?> getEntry({
    required String line,
    required String fromStationCode,
    required String toStationCode,
  }) async {
    final doc = await _firestore
        .collection('line_reference_profiles')
        .doc(LineReferenceProfile.docIdFor(line, fromStationCode, toStationCode))
        .get();
    final data = doc.data();
    if (data == null) return null;
    return LineReferenceProfile.fromFirestore(data);
  }
}
