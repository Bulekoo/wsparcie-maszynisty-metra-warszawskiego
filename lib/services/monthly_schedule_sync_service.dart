import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/monthly_schedule.dart';

/// Współdzielony w Firestore grafik miesięczny — czyta każdy zatwierdzony
/// użytkownik, edytuje instruktor/administrator (patrz firestore.rules).
/// Cały miesiąc to jeden dokument, nadpisywany całościowo przy każdej
/// zmianie, tak samo jak płachta dnia w CrewRosterSyncService.
class MonthlyScheduleSyncService {
  MonthlyScheduleSyncService({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  Stream<MonthlySchedule?> watch({required String line, required int year, required int month}) {
    return _firestore
        .collection('monthly_schedules')
        .doc(MonthlySchedule.docIdFor(line, year, month))
        .snapshots()
        .map((doc) => doc.exists ? MonthlySchedule.fromFirestore(doc.data()!) : null);
  }

  Future<MonthlySchedule?> get({required String line, required int year, required int month}) async {
    final doc =
        await _firestore.collection('monthly_schedules').doc(MonthlySchedule.docIdFor(line, year, month)).get();
    return doc.exists ? MonthlySchedule.fromFirestore(doc.data()!) : null;
  }

  Future<void> save(MonthlySchedule schedule) {
    return _firestore
        .collection('monthly_schedules')
        .doc(MonthlySchedule.docIdFor(schedule.line, schedule.year, schedule.month))
        .set(schedule.toFirestore());
  }
}
