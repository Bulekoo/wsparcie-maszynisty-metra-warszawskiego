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

  Future<void> save(ReliefRoster roster) {
    return _firestore
        .collection('relief_rosters')
        .doc(ReliefRoster.docIdFor(roster.line, roster.date))
        .set(roster.toFirestore());
  }
}
