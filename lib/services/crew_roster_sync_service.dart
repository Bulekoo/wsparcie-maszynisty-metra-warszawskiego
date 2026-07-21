import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/crew_roster.dart';

/// Współdzielona w Firestore płachta drużyn — czyta każdy zatwierdzony
/// użytkownik, edytuje instruktor/administrator (patrz firestore.rules).
/// Cała tabela danego dnia/linii to jeden dokument, nadpisywany całościowo
/// przy każdej zmianie (tabela jest mała, kilkadziesiąt wierszy).
class CrewRosterSyncService {
  CrewRosterSyncService({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  Stream<CrewRoster?> watch({required String line, required String date}) {
    return _firestore
        .collection('crew_rosters')
        .doc(CrewRoster.docIdFor(line, date))
        .snapshots()
        .map((doc) => doc.exists ? CrewRoster.fromFirestore(doc.data()!) : null);
  }

  Future<void> save(CrewRoster roster) {
    return _firestore
        .collection('crew_rosters')
        .doc(CrewRoster.docIdFor(roster.line, roster.date))
        .set(roster.toFirestore());
  }
}
