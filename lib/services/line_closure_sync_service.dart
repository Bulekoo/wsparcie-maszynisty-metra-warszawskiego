import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/line_closure.dart';

class LineClosureSyncService {
  LineClosureSyncService({FirebaseFirestore? firestore}) : _injectedFirestore = firestore;

  final FirebaseFirestore? _injectedFirestore;

  // Leniwy dostęp — patrz ShiftRepository. LineClosureProvider tworzy ten
  // serwis w inicjalizatorze pola, a sam provider powstaje przy starcie
  // aplikacji (main.dart), więc rozwiązywanie instancji w konstruktorze
  // wiązałoby powstanie providera z gotowością Firebase.
  FirebaseFirestore get _firestore => _injectedFirestore ?? FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _collection =>
      _firestore.collection('line_closures');

  Future<void> create(LineClosure closure) =>
      _collection.add(closure.toFirestore());

  Future<void> clear(
    String id, {
    required String clearedByUid,
    required String clearedByName,
  }) => _collection.doc(id).update({
    'status': LineClosureStatus.cleared.code,
    'clearedByUid': clearedByUid,
    'clearedByName': clearedByName,
    'clearedAt': FieldValue.serverTimestamp(),
  });

  /// Aktywne (nie zakończone) zamknięcia danej linii — zasila baner na
  /// ekranie głównym, skracanie kursu w zegarze punktualności i czerwone
  /// podświetlenie na "Sytuacji ruchowej".
  Stream<List<LineClosure>> watchActiveForLine(String line) {
    return _collection
        .where('line', isEqualTo: line)
        .where('status', isEqualTo: LineClosureStatus.active.code)
        .snapshots()
        .map(
          (snap) =>
              snap.docs.map((d) => LineClosure.fromFirestore(d.id, d.data())).toList(),
        );
  }

  /// Wszystkie (aktywne + zakończone) dla danej linii — do ekranu przeglądu.
  Stream<List<LineClosure>> watchAllForLine(String line) {
    return _collection
        .where('line', isEqualTo: line)
        .orderBy('createdAt', descending: true)
        .snapshots()
        .map(
          (snap) =>
              snap.docs.map((d) => LineClosure.fromFirestore(d.id, d.data())).toList(),
        );
  }
}
