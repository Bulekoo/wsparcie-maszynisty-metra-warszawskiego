import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/team_shift_hours.dart';

/// Skonfigurowane godziny pracy drużyn 1-36 (patrz [TeamShiftHoursSettings])
/// — jeden współdzielony dokument w kolekcji `settings` (patrz
/// firestore.rules: `settings/{docId}`, czyta każdy zatwierdzony użytkownik,
/// zapisuje wyłącznie administrator).
class TeamShiftHoursService {
  TeamShiftHoursService({FirebaseFirestore? firestore})
    : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  DocumentReference<Map<String, dynamic>> get _doc =>
      _firestore.collection('settings').doc('team_shift_hours');

  Future<TeamShiftHoursSettings> get() async {
    final snap = await _doc.get();
    return TeamShiftHoursSettings.fromMap(snap.data());
  }

  Future<void> save(TeamShiftHoursSettings settings) {
    return _doc.set(settings.toMap());
  }
}
