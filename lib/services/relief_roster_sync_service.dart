import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/relief_roster.dart';

/// Współdzielona w Firestore płachta podziału stacji dla maszynistów
/// manewrowych — czyta każdy zatwierdzony użytkownik, edytuje instruktor/
/// administrator (patrz firestore.rules).
class ReliefRosterSyncService {
  ReliefRosterSyncService({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  Stream<ReliefRoster?> watch({required String line, required String date}) {
    return _firestore
        .collection('relief_rosters')
        .doc(ReliefRoster.docIdFor(line, date))
        .snapshots()
        .map((doc) => doc.exists ? ReliefRoster.fromFirestore(doc.data()!) : null);
  }

  Future<ReliefRoster?> get({required String line, required String date}) async {
    final doc = await _firestore.collection('relief_rosters').doc(ReliefRoster.docIdFor(line, date)).get();
    return doc.exists ? ReliefRoster.fromFirestore(doc.data()!) : null;
  }

  /// Daty (yyyy-MM-dd), dla których na danej linii już istnieje płachta stacji
  /// manewrowych — patrz CrewRosterSyncService.getExistingDates.
  Future<List<String>> getExistingDates({required String line}) async {
    final snap = await _firestore.collection('relief_rosters').where('line', isEqualTo: line).get();
    return snap.docs.map((d) => d.data()['date'] as String? ?? '').where((d) => d.isNotEmpty).toList();
  }

  Future<void> save(ReliefRoster roster) {
    return _firestore
        .collection('relief_rosters')
        .doc(ReliefRoster.docIdFor(roster.line, roster.date))
        .set(roster.toFirestore());
  }
}
