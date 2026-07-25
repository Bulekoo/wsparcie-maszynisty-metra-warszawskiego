import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/szlak_travel_times.dart';

/// Czasy przejazdu między sąsiednimi stacjami (patrz [SzlakTravelTimes]) —
/// jeden współdzielony dokument na linię w kolekcji `settings` (patrz
/// firestore.rules: `settings/{docId}`, czyta każdy zatwierdzony użytkownik,
/// zapisuje wyłącznie administrator) — ten sam wzorzec co
/// RosterAutomationSettingsService.
class SzlakTravelTimeService {
  SzlakTravelTimeService({FirebaseFirestore? firestore}) : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  DocumentReference<Map<String, dynamic>> _doc(String line) =>
      _firestore.collection('settings').doc('szlak_travel_times_$line');

  Future<SzlakTravelTimes> get(String line) async {
    final snap = await _doc(line).get();
    return SzlakTravelTimes.fromMap(line, snap.data());
  }

  Future<void> save(SzlakTravelTimes settings) {
    return _doc(settings.line).set(settings.toMap());
  }
}
