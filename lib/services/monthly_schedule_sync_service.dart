import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/monthly_schedule.dart';
import '../models/monthly_schedule_edit.dart';

/// Współdzielony w Firestore grafik miesięczny — czyta każdy zatwierdzony
/// użytkownik, edytuje instruktor/administrator (patrz firestore.rules).
/// Cały miesiąc to jeden dokument. Pojedyncze edycje z ekranu idą przez
/// [applyEdit] (transakcja na aktualnym dokumencie); [save] całości zostaje
/// dla importu ze zdjęcia, który sam scala się z aktualnym stanem.
class MonthlyScheduleSyncService {
  MonthlyScheduleSyncService({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  DocumentReference<Map<String, dynamic>> _doc(String line, int year, int month) =>
      _firestore.collection('monthly_schedules').doc(MonthlySchedule.docIdFor(line, year, month));

  Stream<MonthlySchedule?> watch({required String line, required int year, required int month}) {
    return _doc(line, year, month)
        .snapshots()
        .map((doc) => doc.exists ? MonthlySchedule.fromFirestore(doc.data()!) : null);
  }

  Future<MonthlySchedule?> get({required String line, required int year, required int month}) async {
    final doc = await _doc(line, year, month).get();
    return doc.exists ? MonthlySchedule.fromFirestore(doc.data()!) : null;
  }

  Future<void> save(MonthlySchedule schedule) {
    return _doc(schedule.line, schedule.year, schedule.month).set(schedule.toFirestore());
  }

  /// Nakłada jedną zmianę na AKTUALNY dokument w transakcji: odczyt →
  /// [MonthlyScheduleEdit.apply] → zapis. Dzięki temu równoległa edycja
  /// innego instruktora nie ginie, a Firestore sam powtórzy transakcję,
  /// gdy dokument zmienił się między odczytem a zapisem. Transakcja wymaga
  /// połączenia z serwerem — offline (zwłaszcza na web, bez persystencji)
  /// rzuca wyjątek, i tak ma być: lepiej powiedzieć, że zmiana nie została
  /// zapisana, niż udawać sukces i później nadpisać cudzą pracę.
  Future<void> applyEdit({
    required String line,
    required int year,
    required int month,
    required MonthlyScheduleEdit edit,
  }) {
    final ref = _doc(line, year, month);
    return _firestore.runTransaction((tx) async {
      final snapshot = await tx.get(ref);
      final current = snapshot.exists
          ? MonthlySchedule.fromFirestore(snapshot.data()!)
          : MonthlySchedule(line: line, year: year, month: month);
      tx.set(ref, edit.apply(current).toFirestore());
    });
  }
}
