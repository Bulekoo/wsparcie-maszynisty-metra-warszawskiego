import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../data/database_helper.dart';

/// Kolejka odroczonych zapisów do Firestore dla usług "best-effort" (patrz
/// RunConfirmationSyncService/MotionDetectionEventSyncService) — próbuje
/// zapisać od razu, a jeśli się nie uda (brak sieci), zamiast po prostu
/// tracić zapis, dokłada go do lokalnej tabeli [sync_outbox] i próbuje
/// ponownie przy najbliższej okazji ([flush], wołane przy powrocie appki na
/// pierwszy plan i okresowo — patrz main.dart).
///
/// Kolejność ma znaczenie: [flush] przetwarza wiersze w kolejności FIFO
/// (rosnące id) i kontynuuje mimo błędu pojedynczego wiersza — dzięki temu
/// np. `markCorrected` na dokumencie, który jeszcze nie dotarł (bo jego
/// własny `push` wciąż czeka w kolejce), poprawnie zostaje w kolejce i
/// zadziała dopiero PO tym, jak wcześniej dodany `push` się powiedzie.
class SyncOutboxService {
  SyncOutboxService({FirebaseFirestore? firestore}) : _injectedFirestore = firestore;

  final FirebaseFirestore? _injectedFirestore;

  // Leniwy dostęp — patrz ShiftRepository: ten serwis powstaje pośrednio już
  // w inicjalizatorze pola ShiftProvider (przez ShiftMotionSampleSyncService),
  // więc rozwiązywanie FirebaseFirestore.instance w konstruktorze wywracało
  // samo utworzenie providera, zanim cokolwiek sięgnęło do sieci.
  FirebaseFirestore get _firestore => _injectedFirestore ?? FirebaseFirestore.instance;

  Future<void> setOrQueue({
    required String collection,
    required String docId,
    required Map<String, dynamic> payload,
  }) async {
    try {
      await _firestore.collection(collection).doc(docId).set(payload);
    } catch (_) {
      await _enqueue(collection: collection, docId: docId, operation: 'set', payload: payload);
    }
  }

  Future<void> updateOrQueue({
    required String collection,
    required String docId,
    required Map<String, dynamic> payload,
  }) async {
    try {
      await _firestore.collection(collection).doc(docId).update(payload);
    } catch (_) {
      await _enqueue(collection: collection, docId: docId, operation: 'update', payload: payload);
    }
  }

  Future<void> _enqueue({
    required String collection,
    required String docId,
    required String operation,
    required Map<String, dynamic> payload,
  }) async {
    final db = await DatabaseHelper.instance.database;
    await db.insert('sync_outbox', {
      'collection': collection,
      'docId': docId,
      'operation': operation,
      'payload': jsonEncode(payload),
      'createdAt': DateTime.now().toIso8601String(),
    });
  }

  /// Próbuje zrealizować wszystkie oczekujące zapisy, w kolejności FIFO —
  /// udane usuwa z kolejki, nieudane zostawia i przechodzi dalej (nie
  /// przerywa całej serii na pierwszym błędzie).
  Future<void> flush() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query('sync_outbox', orderBy: 'id ASC');
    for (final row in rows) {
      final collection = row['collection'] as String;
      final docId = row['docId'] as String;
      final operation = row['operation'] as String;
      final payload = jsonDecode(row['payload'] as String) as Map<String, dynamic>;
      try {
        final doc = _firestore.collection(collection).doc(docId);
        if (operation == 'update') {
          await doc.update(payload);
        } else {
          await doc.set(payload);
        }
        await db.delete('sync_outbox', where: 'id = ?', whereArgs: [row['id']]);
      } catch (_) {
        // Zostaw w kolejce, spróbuj ponownie przy kolejnym flush().
      }
    }
  }
}
