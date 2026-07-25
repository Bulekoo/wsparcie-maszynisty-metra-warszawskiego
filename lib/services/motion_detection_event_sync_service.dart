import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/motion_detection_event.dart';
import 'sync_outbox_service.dart';

/// Log zdarzeń auto-wykrycia odjazdu w Firestore — wyłącznie do wglądu
/// administratora (kafelek monitoringu), best-effort tak samo jak
/// RunConfirmationSyncService: brak sieci nie blokuje potwierdzenia odjazdu,
/// zapis czeka w lokalnej kolejce (patrz SyncOutboxService) do najbliższej
/// okazji zamiast po prostu ginąć.
class MotionDetectionEventSyncService {
  MotionDetectionEventSyncService({FirebaseFirestore? firestore, SyncOutboxService? outbox})
      : _firestore = firestore ?? FirebaseFirestore.instance,
        _outbox = outbox ?? SyncOutboxService(firestore: firestore);

  final FirebaseFirestore _firestore;
  final SyncOutboxService _outbox;

  Future<void> push(MotionDetectionEvent event) {
    return _outbox.setOrQueue(
      collection: 'motion_detection_events',
      docId: event.docId,
      payload: event.toFirestore(),
    );
  }

  /// Oznacza zdarzenie jako później poprawione ręcznym potwierdzeniem.
  /// Jeśli oryginalny `push` jeszcze nie dotarł (wciąż w kolejce), ten zapis
  /// trafia do tej samej kolejki i zadziała dopiero PO nim (patrz
  /// SyncOutboxService — kolejność FIFO) zamiast dziś po prostu zniknąć.
  /// Znacznik czasu jako zwykły string, nie `FieldValue.serverTimestamp()` —
  /// ten drugi nie da się zapisać w lokalnej kolejce (nie jest JSON-owalny).
  Future<void> markCorrected(String docId) {
    return _outbox.updateOrQueue(
      collection: 'motion_detection_events',
      docId: docId,
      payload: {
        'wasLaterCorrected': true,
        'correctedAt': DateTime.now().toIso8601String(),
      },
    );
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
