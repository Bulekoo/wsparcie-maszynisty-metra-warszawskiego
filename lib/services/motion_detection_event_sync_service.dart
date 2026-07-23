import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/motion_detection_event.dart';

/// Log zdarzeń auto-wykrycia odjazdu w Firestore — wyłącznie do wglądu
/// administratora (kafelek monitoringu), best-effort tak samo jak
/// RunConfirmationSyncService: brak sieci nie blokuje potwierdzenia odjazdu.
class MotionDetectionEventSyncService {
  MotionDetectionEventSyncService({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  Future<void> push(MotionDetectionEvent event) {
    return _firestore.collection('motion_detection_events').doc(event.docId).set(event.toFirestore());
  }

  /// Oznacza zdarzenie jako później poprawione ręcznym potwierdzeniem.
  /// `.update()`, nie `.set(merge:true)` — jeśli oryginalny push nie doszedł
  /// (offline), dokument nie istnieje i ta operacja ma po prostu nic nie
  /// zrobić zamiast tworzyć niekompletny wpis.
  Future<void> markCorrected(String docId) {
    return _firestore.collection('motion_detection_events').doc(docId).update({
      'wasLaterCorrected': true,
      'correctedAt': FieldValue.serverTimestamp(),
    });
  }

  Stream<List<MotionDetectionEvent>> watchRecent({String? line, int limit = 100}) {
    Query<Map<String, dynamic>> query =
        _firestore.collection('motion_detection_events').orderBy('detectedAtSeconds', descending: true);
    if (line != null) {
      query = query.where('line', isEqualTo: line);
    }
    return query.limit(limit).snapshots().map(
          (snapshot) => snapshot.docs.map((doc) => MotionDetectionEvent.fromFirestore(doc.data())).toList(),
        );
  }
}
