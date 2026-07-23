import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/roster_automation_settings.dart';

/// Reguły automatycznego przydziału obiegów drużynom (patrz
/// [RosterAutomationSettings]) — jeden współdzielony dokument w kolekcji
/// `settings` (patrz firestore.rules: `settings/{docId}`, czyta każdy
/// zatwierdzony użytkownik, zapisuje wyłącznie administrator).
class RosterAutomationSettingsService {
  RosterAutomationSettingsService({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  DocumentReference<Map<String, dynamic>> get _doc => _firestore.collection('settings').doc('roster_automation');

  Future<RosterAutomationSettings> get() async {
    final snap = await _doc.get();
    return RosterAutomationSettings.fromMap(snap.data());
  }

  Future<void> save(RosterAutomationSettings settings) {
    return _doc.set(settings.toMap());
  }
}
