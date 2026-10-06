import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/line_speed_restriction.dart';

/// Ile czekamy na potwierdzenie zapisu ograniczenia, zanim uznamy próbę za
/// nieudaną. Firestore bez sieci NIE rzuca błędu — `add()` po prostu nigdy
/// się nie kończy (na web bez persystencji; na telefonie zapis idzie do
/// lokalnej kolejki SDK i też czeka w nieskończoność na potwierdzenie), więc
/// bez limitu przycisk wisiałby w "Zapisywanie..." na zawsze.
const restrictionSaveTimeout = Duration(seconds: 10);

/// Komunikat dla maszynisty po nieudanym zapisie ograniczenia — czysta
/// funkcja, żeby dało się ją przetestować bez Firestore. Nie udaje sukcesu:
/// ograniczenie prędkości to informacja operacyjna i maszynista musi
/// wiedzieć, że instruktor go NIE zobaczy.
String describeRestrictionSaveError(Object error) {
  if (error is TimeoutException) {
    return 'Brak odpowiedzi serwera (brak sieci?) — zgłoszenie nie zostało '
        'potwierdzone. Sprawdź listę ograniczeń, zanim zgłosisz ponownie.';
  }
  if (error is FirebaseException) {
    if (error.code == 'permission-denied') {
      return 'Brak uprawnień do zapisania ograniczenia — zgłoszenie nie zostało zapisane.';
    }
    if (error.code == 'unavailable') {
      return 'Brak sieci — zgłoszenie nie zostało zapisane, spróbuj ponownie.';
    }
    return 'Nie udało się zapisać zgłoszenia (${error.code}).';
  }
  return 'Nie udało się zapisać zgłoszenia: $error';
}

class LineSpeedRestrictionSyncService {
  LineSpeedRestrictionSyncService({FirebaseFirestore? firestore}) : _injectedFirestore = firestore;

  final FirebaseFirestore? _injectedFirestore;

  // Leniwy dostęp — patrz ShiftRepository. LineSpeedRestrictionProvider
  // tworzy ten serwis w inicjalizatorze pola, a sam provider powstaje przy
  // starcie aplikacji (main.dart).
  FirebaseFirestore get _firestore => _injectedFirestore ?? FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _collection =>
      _firestore.collection('line_speed_restrictions');

  /// Rzuca [TimeoutException] po [restrictionSaveTimeout] bez potwierdzenia
  /// — wywołujący musi to pokazać, a nie udawać, że zapis się udał.
  Future<void> create(LineSpeedRestriction restriction) =>
      _collection.add(restriction.toFirestore()).timeout(restrictionSaveTimeout);

  Future<void> confirm(
    String id, {
    required String confirmedByUid,
    required String confirmedByName,
  }) => _collection.doc(id).update({
    'status': RestrictionStatus.confirmed.code,
    'confirmedByUid': confirmedByUid,
    'confirmedByName': confirmedByName,
    'confirmedAt': FieldValue.serverTimestamp(),
  });

  Future<void> reject(String id) =>
      _collection.doc(id).update({'status': RestrictionStatus.rejected.code});

  Future<void> clear(
    String id, {
    required String clearedByUid,
    required String clearedByName,
  }) => _collection.doc(id).update({
    'status': RestrictionStatus.cleared.code,
    'clearedByUid': clearedByUid,
    'clearedByName': clearedByName,
    'clearedAt': FieldValue.serverTimestamp(),
  });

  /// Aktywne (potwierdzone, nie zakończone) ograniczenia danej linii —
  /// zasila baner na ekranie głównym i sprawdzanie zbliżania się w zegarze
  /// punktualności.
  Stream<List<LineSpeedRestriction>> watchActiveForLine(String line) {
    return _collection
        .where('line', isEqualTo: line)
        .where('status', isEqualTo: RestrictionStatus.confirmed.code)
        .snapshots()
        .map(
          (snap) => snap.docs
              .map((d) => LineSpeedRestriction.fromFirestore(d.id, d.data()))
              .toList(),
        );
  }

  /// Wszystkie (oczekujące + aktywne + zakończone/odrzucone) dla danej linii
  /// — do ekranu przeglądu/potwierdzania, żeby zgłaszający też widział
  /// status swojego zgłoszenia.
  Stream<List<LineSpeedRestriction>> watchAllForLine(String line) {
    return _collection
        .where('line', isEqualTo: line)
        .orderBy('createdAt', descending: true)
        .snapshots()
        .map(
          (snap) => snap.docs
              .map((d) => LineSpeedRestriction.fromFirestore(d.id, d.data()))
              .toList(),
        );
  }
}
