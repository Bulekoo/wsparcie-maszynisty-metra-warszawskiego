import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/run_confirmation.dart';

/// Współdzielona kopia potwierdzeń odjazdu w Firestore, używana wyłącznie do
/// zasilania widoku "Sytuacja ruchowa" (pozycje kursów zgłaszane przez
/// wszystkich maszynistów). Lokalny SQLite ([DepartureConfirmationRepository])
/// pozostaje źródłem prawdy dla własnych potwierdzeń na tym urządzeniu i
/// działa w pełni offline; ten serwis tylko best-effort dokłada kopię w
/// chmurze, gdy jest zasięg.
class RunConfirmationSyncService {
  RunConfirmationSyncService({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  Future<void> push(RunConfirmation confirmation) {
    return _firestore
        .collection('run_confirmations')
        .doc(confirmation.docId)
        .set(confirmation.toFirestore());
  }

  /// Kasuje wszystkie potwierdzenia dla danej linii i dnia — używane przez
  /// przycisk administratora "Resetuj sytuację ruchową". Pozycje pociągów
  /// wrócą do czystego rozkładu, dopóki ktoś nie potwierdzi kolejnego
  /// odjazdu (patrz firestore.rules — kasować może tylko administrator).
  Future<void> clearForLine({required String line, required String confirmationDate}) async {
    final docs = await _firestore
        .collection('run_confirmations')
        .where('line', isEqualTo: line)
        .where('confirmationDate', isEqualTo: confirmationDate)
        .get();
    final batch = _firestore.batch();
    for (final doc in docs.docs) {
      batch.delete(doc.reference);
    }
    await batch.commit();
  }

  /// Wszystkie potwierdzenia dla danej linii i dzisiejszej daty, na żywo —
  /// odświeża się automatycznie, gdy ktoś inny potwierdzi odjazd.
  Stream<List<RunConfirmation>> watchToday({
    required String line,
    required String confirmationDate,
  }) {
    return _firestore
        .collection('run_confirmations')
        .where('line', isEqualTo: line)
        .where('confirmationDate', isEqualTo: confirmationDate)
        .snapshots()
        .map((snapshot) => snapshot.docs.map((doc) => RunConfirmation.fromFirestore(doc.data())).toList());
  }
}
