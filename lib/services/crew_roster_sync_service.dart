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

  Future<CrewRoster?> get({required String line, required String date}) async {
    final doc = await _firestore.collection('crew_rosters').doc(CrewRoster.docIdFor(line, date)).get();
    return doc.exists ? CrewRoster.fromFirestore(doc.data()!) : null;
  }

  /// Daty (yyyy-MM-dd), dla których na danej linii już istnieje płachta —
  /// używane do ograniczenia widoczności przyszłych dni tylko do tych już
  /// dodanych (patrz DutyRosterScreen._pickDate).
  Future<List<String>> getExistingDates({required String line}) async {
    final snap = await _firestore.collection('crew_rosters').where('line', isEqualTo: line).get();
    return snap.docs.map((d) => d.data()['date'] as String? ?? '').where((d) => d.isNotEmpty).toList();
  }

  Future<void> save(CrewRoster roster) {
    return _firestore
        .collection('crew_rosters')
        .doc(CrewRoster.docIdFor(roster.line, roster.date))
        .set(roster.toFirestore());
  }
}
