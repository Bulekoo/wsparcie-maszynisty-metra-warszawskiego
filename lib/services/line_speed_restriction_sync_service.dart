import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/line_speed_restriction.dart';

class LineSpeedRestrictionSyncService {
  LineSpeedRestrictionSyncService({FirebaseFirestore? firestore}) : _injectedFirestore = firestore;

  final FirebaseFirestore? _injectedFirestore;

  // Leniwy dostęp — patrz ShiftRepository. LineSpeedRestrictionProvider
  // tworzy ten serwis w inicjalizatorze pola, a sam provider powstaje przy
  // starcie aplikacji (main.dart).
  FirebaseFirestore get _firestore => _injectedFirestore ?? FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _collection =>
      _firestore.collection('line_speed_restrictions');

  Future<void> create(LineSpeedRestriction restriction) =>
      _collection.add(restriction.toFirestore());

  Future<void> confirm(
    String id, {
    required String confirmedByUid,
    required String confirmedByName,
  }) => _collection.doc(id).update({
    'status': RestrictionStatus.confirmed.code,
    'confirmedByUid': confirmedByUid,
    'confirmedByName': confirmedByName,
    'confirmedAt': FieldValue.serverTimestamp(),
  });

  Future<void> reject(String id) =>
      _collection.doc(id).update({'status': RestrictionStatus.rejected.code});

  Future<void> clear(
    String id, {
    required String clearedByUid,
    required String clearedByName,
  }) => _collection.doc(id).update({
    'status': RestrictionStatus.cleared.code,
    'clearedByUid': clearedByUid,
    'clearedByName': clearedByName,
    'clearedAt': FieldValue.serverTimestamp(),
  });

  /// Aktywne (potwierdzone, nie zakończone) ograniczenia danej linii —
  /// zasila baner na ekranie głównym i sprawdzanie zbliżania się w zegarze
  /// punktualności.
  Stream<List<LineSpeedRestriction>> watchActiveForLine(String line) {
    return _collection
        .where('line', isEqualTo: line)
        .where('status', isEqualTo: RestrictionStatus.confirmed.code)
        .snapshots()
        .map(
          (snap) => snap.docs
              .map((d) => LineSpeedRestriction.fromFirestore(d.id, d.data()))
              .toList(),
        );
  }

  /// Wszystkie (oczekujące + aktywne + zakończone/odrzucone) dla danej linii
  /// — do ekranu przeglądu/potwierdzania, żeby zgłaszający też widział
  /// status swojego zgłoszenia.
  Stream<List<LineSpeedRestriction>> watchAllForLine(String line) {
    return _collection
        .where('line', isEqualTo: line)
        .orderBy('createdAt', descending: true)
        .snapshots()
        .map(
          (snap) => snap.docs
              .map((d) => LineSpeedRestriction.fromFirestore(d.id, d.data()))
              .toList(),
        );
  }
}
