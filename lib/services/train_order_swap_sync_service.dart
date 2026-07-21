import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/train_order_swap.dart';

/// Współdzielone w Firestore ręczne zamiany kolejności kursów na "Sytuacji
/// ruchowej" — widoczne dla wszystkich (żeby maszyniści i instruktorzy na
/// każdym urządzeniu widzieli tę samą, skorygowaną kolejność), ale
/// zapisywać/kasować może tylko instruktor/administrator (patrz firestore.rules).
class TrainOrderSwapSyncService {
  TrainOrderSwapSyncService({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  /// Włącza zamianę, jeśli nieaktywna, albo ją cofa, jeśli już obowiązuje —
  /// prosty przełącznik zamiast osobnych metod swap/unswap.
  Future<void> toggle({
    required String line,
    required String confirmationDate,
    required String obiegA,
    required String obiegB,
    required String reporterId,
    required String reporterName,
  }) async {
    final docId = TrainOrderSwap.docIdFor(line, confirmationDate, obiegA, obiegB);
    final ref = _firestore.collection('train_order_swaps').doc(docId);
    final existing = await ref.get();
    if (existing.exists) {
      await ref.delete();
    } else {
      final swap = TrainOrderSwap(
        line: line,
        confirmationDate: confirmationDate,
        obiegA: obiegA,
        obiegB: obiegB,
        swappedAtSeconds: DateTime.now().difference(DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day)).inSeconds,
        reporterId: reporterId,
        reporterName: reporterName,
      );
      await ref.set(swap.toFirestore());
    }
  }

  /// Kasuje wszystkie ręczne zamiany kolejności dla danej linii i dnia —
  /// część resetu "Sytuacji ruchowej" wykonywanego przez administratora.
  Future<void> clearForLine({required String line, required String confirmationDate}) async {
    final docs = await _firestore
        .collection('train_order_swaps')
        .where('line', isEqualTo: line)
        .where('confirmationDate', isEqualTo: confirmationDate)
        .get();
    final batch = _firestore.batch();
    for (final doc in docs.docs) {
      batch.delete(doc.reference);
    }
    await batch.commit();
  }

  Stream<List<TrainOrderSwap>> watchToday({
    required String line,
    required String confirmationDate,
  }) {
    return _firestore
        .collection('train_order_swaps')
        .where('line', isEqualTo: line)
        .where('confirmationDate', isEqualTo: confirmationDate)
        .snapshots()
        .map((snapshot) =>
            snapshot.docs.map((doc) => TrainOrderSwap.fromFirestore(doc.data())).toList());
  }
}
