import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/incident.dart';

/// Współdzielona kopia zgłoszeń w Firestore — widoczna dla
/// instruktora/administratora niezależnie od urządzenia, na którym
/// maszynista zgłosił usterkę. Lokalny SQLite pozostaje źródłem prawdy
/// dla własnej historii zgłoszeń danego urządzenia i działa w pełni
/// offline; ten serwis tylko dokłada (lub douzupełnia) kopię w chmurze,
/// gdy jest zasięg.
class IncidentSyncService {
  IncidentSyncService({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  Future<void> push(Incident incident, {required String reporterId, required String reporterName}) {
    return _firestore
        .collection('incidents')
        .add(incident.toFirestore(reporterId: reporterId, reporterName: reporterName));
  }

  /// Wszystkie zgłoszenia od wszystkich maszynistów — dla instruktora/administratora.
  Future<List<Incident>> fetchAll() async {
    final snapshot =
        await _firestore.collection('incidents').orderBy('timestamp', descending: true).get();
    return snapshot.docs.map((doc) => Incident.fromFirestore(doc.data())).toList();
  }
}
