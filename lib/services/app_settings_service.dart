import 'package:cloud_firestore/cloud_firestore.dart';

/// Globalne ustawienia aplikacji — jeden współdzielony dokument. Na razie
/// tylko liczba dni przed wygaśnięciem autoryzacji, po przekroczeniu której
/// pokazujemy ostrzeżenie (baner na ekranie głównym + powiadomienie
/// przeglądarki). Czyta każdy zatwierdzony użytkownik, zapisuje wyłącznie
/// administrator (patrz firestore.rules, kolekcja `settings`).
class AppSettingsService {
  AppSettingsService({FirebaseFirestore? firestore}) : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  static const defaultAuthorizationWarningDays = 7;
  static const authorizationWarningDayOptions = [1, 3, 7, 14];

  DocumentReference<Map<String, dynamic>> get _doc => _firestore.collection('settings').doc('app');

  Future<int> getAuthorizationWarningDays() async {
    final snap = await _doc.get();
    final value = snap.data()?['authorizationWarningDays'];
    if (value is int && authorizationWarningDayOptions.contains(value)) return value;
    return defaultAuthorizationWarningDays;
  }

  Future<void> setAuthorizationWarningDays(int days) {
    return _doc.set({'authorizationWarningDays': days}, SetOptions(merge: true));
  }
}
