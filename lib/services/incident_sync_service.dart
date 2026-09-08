import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/incident.dart';

/// Współdzielona kopia zgłoszeń w Firestore — widoczna dla
/// instruktora/administratora niezależnie od urządzenia, na którym
/// maszynista zgłosił usterkę. Lokalny SQLite pozostaje źródłem prawdy
/// dla własnej historii zgłoszeń danego urządzenia i działa w pełni
/// offline; ten serwis tylko dokłada (lub douzupełnia) kopię w chmurze,
/// gdy jest zasięg.
class IncidentSyncService {
  IncidentSyncService({FirebaseFirestore? firestore}) : _injectedFirestore = firestore;

  final FirebaseFirestore? _injectedFirestore;

  // Leniwy dostęp — patrz ShiftRepository: IncidentProvider tworzy ten serwis
  // w inicjalizatorze pola, a sam powstaje przy starcie aplikacji.
  FirebaseFirestore get _firestore => _injectedFirestore ?? FirebaseFirestore.instance;

  /// Zwraca id nowo utworzonego dokumentu — wywołujący zapamiętuje je lokalnie
  /// (patrz IncidentRepository.setFirestoreId), żeby późniejsza edycja albo
  /// usunięcie z tego samego urządzenia mogły trafić w ten sam dokument.
  Future<String> push(Incident incident, {required String reporterId, required String reporterName}) async {
    final doc = await _firestore
        .collection('incidents')
        .add(incident.toFirestore(reporterId: reporterId, reporterName: reporterName));
    return doc.id;
  }

  /// Edytuje tylko pola faktycznie oferowane do zmiany po zapisaniu
  /// zgłoszenia (patrz [Incident.copyWithEdits]) — lokalizacja/rodzaj/skład
  /// zostają, jak zgłoszono.
  Future<void> update(
    String firestoreId, {
    required IncidentSeverity severity,
    required String description,
  }) {
    return _firestore.collection('incidents').doc(firestoreId).update({
      'severity': severity.name,
      'description': description,
    });
  }

  Future<void> delete(String firestoreId) {
    return _firestore.collection('incidents').doc(firestoreId).delete();
  }

  /// Wszystkie zgłoszenia od wszystkich maszynistów — dla instruktora/administratora.
  Future<List<Incident>> fetchAll() async {
    final snapshot =
        await _firestore.collection('incidents').orderBy('timestamp', descending: true).get();
    return snapshot.docs.map((doc) => Incident.fromFirestore(doc.data(), firestoreId: doc.id)).toList();
  }

  /// Wszystkie wpisy książki pokładowej (zgłoszenia usterek i ich usunięcia)
  /// jednego składu, chronologicznie — widoczne dla każdego zatwierdzonego
  /// użytkownika (patrz firestore.rules), nie tylko instruktora/admina, bo
  /// to współdzielona książka, a nie prywatna historia zgłoszeń.
  Future<List<Incident>> fetchForTrain(String trainNumber) async {
    final snapshot = await _firestore
        .collection('incidents')
        .where('isRollingStockFault', isEqualTo: true)
        .where('trainNumber', isEqualTo: trainNumber)
        .orderBy('timestamp')
        .get();
    return snapshot.docs.map((doc) => Incident.fromFirestore(doc.data(), firestoreId: doc.id)).toList();
  }

  /// Wszystkie zgłoszenia/usunięcia usterek taboru, każdego składu naraz —
  /// do zbudowania przeglądu "który skład ma otwarte usterki" bez odpytywania
  /// osobno każdego składu z zestawienia taboru.
  Future<List<Incident>> fetchAllRollingStockFaults() async {
    final snapshot =
        await _firestore.collection('incidents').where('isRollingStockFault', isEqualTo: true).get();
    return snapshot.docs.map((doc) => Incident.fromFirestore(doc.data(), firestoreId: doc.id)).toList();
  }
}
