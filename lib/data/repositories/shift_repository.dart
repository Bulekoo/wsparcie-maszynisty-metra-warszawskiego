import 'package:cloud_firestore/cloud_firestore.dart';

import '../../models/shift.dart';
import '../../models/staff_position.dart';

class ShiftRepository {
  // Leniwy dostęp zamiast pola inicjalizowanego w konstruktorze: odwołanie do
  // FirebaseFirestore.instance rzuca wyjątek, jeśli Firebase nie został
  // zainicjalizowany (np. w testach widgetów) — dzięki temu wyjątek pojawia
  // się dopiero przy realnym użyciu repozytorium, a nie już przy tworzeniu
  // ShiftProvider, co pozwala go złapać istniejącą obsługą try/catch.
  FirebaseFirestore get _firestore => FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _collection =>
      _firestore.collection('shifts');

  Future<String> startShift({
    required String uid,
    required String driverName,
    // „Jako kto dziś" — zapisywany jest kod stanowiska; `maszynista` i
    // `starszy_maszynista` to jazda (po nich Cloud Function przedłuża
    // autoryzacje), więc tych kodów nie wolno zmieniać.
    required StaffPosition role,
    required int lineId,
    required String lineName,
    String? dayTypeCode,
    String? obiegNumber,
    String? trainNumber,
    String? serviceNumber,
    int? preChecklistDone,
    int? preChecklistTotal,
  }) async {
    final docRef = await _collection.add({
      'uid': uid,
      'driverName': driverName,
      'role': role.code,
      'lineId': lineId,
      'lineName': lineName,
      'dayTypeCode': dayTypeCode,
      'obiegNumber': obiegNumber,
      'trainNumber': trainNumber,
      'serviceNumber': serviceNumber,
      'status': ShiftStatus.active.code,
      'startedAt': FieldValue.serverTimestamp(),
      'endedAt': null,
      'preChecklistDone': preChecklistDone,
      'preChecklistTotal': preChecklistTotal,
      'postChecklistDone': null,
      'postChecklistTotal': null,
      'departures': [],
      'incidents': [],
    });
    return docRef.id;
  }

  Future<void> endShift({
    required String shiftId,
    required List<ShiftDeparture> departures,
    required List<ShiftIncidentSummary> incidents,
    int? postChecklistDone,
    int? postChecklistTotal,
    String? instructorNotes,
  }) async {
    await _collection.doc(shiftId).update({
      'status': ShiftStatus.ended.code,
      'endedAt': FieldValue.serverTimestamp(),
      'departures': departures.map((d) => d.toMap()).toList(),
      'incidents': incidents.map((i) => i.toMap()).toList(),
      'postChecklistDone': postChecklistDone,
      'postChecklistTotal': postChecklistTotal,
      if (instructorNotes != null && instructorNotes.isNotEmpty)
        'instructorNotes': instructorNotes,
    });
  }

  Future<Shift?> getActiveShiftForUser(String uid) async {
    final snap = await _collection
        .where('uid', isEqualTo: uid)
        .where('status', isEqualTo: ShiftStatus.active.code)
        .limit(1)
        .get();
    if (snap.docs.isEmpty) return null;
    return Shift.fromMap(snap.docs.first.id, snap.docs.first.data());
  }

  Future<List<Shift>> getShiftsForUser(String uid) async {
    final snap = await _collection
        .where('uid', isEqualTo: uid)
        .orderBy('startedAt', descending: true)
        .get();
    return snap.docs.map((d) => Shift.fromMap(d.id, d.data())).toList();
  }

  Future<List<Shift>> getShiftsForLine(String lineName) async {
    final snap = await _collection
        .where('lineName', isEqualTo: lineName)
        .orderBy('startedAt', descending: true)
        .get();
    return snap.docs.map((d) => Shift.fromMap(d.id, d.data())).toList();
  }

  Future<Shift?> getShift(String shiftId) async {
    final doc = await _collection.doc(shiftId).get();
    if (!doc.exists) return null;
    return Shift.fromMap(doc.id, doc.data()!);
  }

  /// Wszystkie aktualnie trwające służby (dowolnej linii/osoby) — używane do
  /// pokazania instruktorowi, kto jest teraz aktywny na zmianie (patrz
  /// AuthorizationsScreen).
  ///
  /// Z [fromServer] odczyt pomija pamięć urządzenia i bez sieci kończy się
  /// błędem — do miejsc, w których lista „z pamięci" byłaby gorsza niż jej
  /// brak (adresat rozkazu szczególnego musi mieć służbę trwającą TERAZ, a
  /// nie kwadrans temu, gdy urządzenie ostatnio widziało serwer).
  Future<List<Shift>> getAllActiveShifts({bool fromServer = false}) async {
    final snap = await _collection
        .where('status', isEqualTo: ShiftStatus.active.code)
        .get(fromServer ? const GetOptions(source: Source.server) : null);
    return snap.docs.map((d) => Shift.fromMap(d.id, d.data())).toList();
  }
}
