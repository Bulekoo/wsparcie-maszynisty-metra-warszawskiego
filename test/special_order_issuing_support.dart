// Wspólne atrapy dla testów wydawania rozkazów (ekran wydawania i tablica).
// Plik nie kończy się na `_test.dart`, więc sam nie jest uruchamiany.
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/data/repositories/shift_repository.dart';
import 'package:maszynista_metra/models/capability.dart';
import 'package:maszynista_metra/models/shift.dart';
import 'package:maszynista_metra/models/special_order.dart';
import 'package:maszynista_metra/models/special_order_template.dart';
import 'package:maszynista_metra/models/staff_position.dart';
import 'package:maszynista_metra/services/auth_service.dart';
import 'package:maszynista_metra/services/special_order_sync_service.dart';

/// „Teraz" we wszystkich testach — niedziela, 14:05.
final kTestNow = DateTime(2026, 11, 29, 14, 5);
const kTestToday = '2026-11-29';

/// Dyspozytor Metra — ma issueSpecialOrders ze stanowiska.
AppUser testDispatcher({String uid = 'dysp1'}) => AppUser(
      uid: uid,
      email: '$uid@example.com',
      firstName: 'Anna',
      lastName: 'Nowak',
      access: const UserAccess(position: StaffPosition.dyspozytorMetra),
    );

/// Maszynista — bez uprawnienia do wydawania.
AppUser testDriver() => AppUser(
      uid: 'masz9',
      email: 'masz9@example.com',
      firstName: 'Piotr',
      lastName: 'Lis',
      access: const UserAccess(position: StaffPosition.maszynista),
    );

Shift testShift(
  String id, {
  required String uid,
  required String driver,
  String line = 'M1',
  String? obieg,
  String? train,
  StaffPosition role = StaffPosition.maszynista,
}) =>
    Shift(
      id: id,
      uid: uid,
      driverName: driver,
      role: role,
      lineId: line == 'M2' ? 2 : 1,
      lineName: line,
      obiegNumber: obieg,
      trainNumber: train,
      status: ShiftStatus.active,
      startedAt: DateTime(2026, 11, 29, 5, 40),
    );

/// Aktywne służby bez Firestore: lista do podmiany w trakcie testu i
/// przełącznik „odczyt się nie udaje".
class FakeShiftRepository extends ShiftRepository {
  List<Shift> shifts;
  bool fail;
  int calls = 0;

  FakeShiftRepository(this.shifts, {this.fail = false});

  @override
  Future<List<Shift>> getAllActiveShifts() async {
    calls++;
    if (fail) throw StateError('permission-denied');
    return List.of(shifts);
  }
}

/// Serwis, któremu wydanie i odwołanie można na zawołanie zepsuć albo
/// wstrzymać — reszta idzie do prawdziwej logiki na FakeFirebaseFirestore.
class ControllableOrderService extends SpecialOrderSyncService {
  ControllableOrderService(FirebaseFirestore firestore) : super(firestore: firestore);

  /// Błędy rzucane przez kolejne wywołania `issue` (zdejmowane z przodu).
  final List<Object> issueErrors = [];

  /// Zapis dochodzi do bazy, a mimo to wywołanie kończy się błędem — jak
  /// przy przekroczonym limicie czasu, gdy odpowiedź serwera przepadła.
  bool issueWritesBeforeFailing = false;

  /// Gdy ustawione, `issue` czeka na ten sygnał (stan „w toku").
  Completer<void>? issueGate;
  int issueCalls = 0;

  final List<Object> revokeErrors = [];
  int revokeCalls = 0;

  @override
  Future<String> issue(SpecialOrder order, {String? id}) async {
    issueCalls++;
    final gate = issueGate;
    if (gate != null) await gate.future;
    if (issueErrors.isNotEmpty) {
      final error = issueErrors.removeAt(0);
      if (issueWritesBeforeFailing) await super.issue(order, id: id);
      throw error;
    }
    return super.issue(order, id: id);
  }

  @override
  Future<void> revoke(
    String id, {
    required String byUid,
    required String byName,
    required DateTime at,
    String reason = '',
  }) async {
    revokeCalls++;
    if (revokeErrors.isNotEmpty) throw revokeErrors.removeAt(0);
    return super.revoke(id, byUid: byUid, byName: byName, at: at, reason: reason);
  }
}

/// Serwis, którego strumień tablicy kontroluje test: brak danych (wieczne
/// ładowanie), błąd, a po ponowieniu — kolejny strumień z listy.
class ScriptedStreamService extends SpecialOrderSyncService {
  ScriptedStreamService(FirebaseFirestore firestore, this.streams) : super(firestore: firestore);

  final List<Stream<List<SpecialOrder>>> streams;
  int watchCalls = 0;

  @override
  Stream<List<SpecialOrder>> watchIssuedOn(String orderDate) {
    final index = watchCalls++;
    return index < streams.length ? streams[index] : super.watchIssuedOn(orderDate);
  }
}

FirebaseException firestoreError(String code) => FirebaseException(plugin: 'cloud_firestore', code: code);

SpecialOrder testOrder({
  SpecialOrderKind kind = SpecialOrderKind.s,
  SpecialOrderPlace place = SpecialOrderPlace.m1,
  String number = '7',
  String trainLabel = '5/23',
  String recipientUid = 'masz1',
  String recipientName = 'Jan Kowalski',
  String issuedByUid = 'dysp1',
  String issuedByName = 'Anna Nowak',
  String orderDate = kTestToday,
  DateTime? issuedAt,
  List<SpecialOrderClause>? clauses,
}) =>
    SpecialOrder(
      kind: kind,
      templateVersion: specialOrderTemplateFor(kind).version,
      place: place,
      number: number,
      trainLabel: trainLabel,
      orderDate: orderDate,
      clauses: clauses ??
          [
            SpecialOrderClause.fromTemplate(specialOrderTemplateFor(kind), kind == SpecialOrderKind.s ? 's1b' : 'o1c'),
          ],
      issuedByUid: issuedByUid,
      issuedByName: issuedByName,
      issuedAt: issuedAt ?? DateTime(2026, 11, 29, 14, 4),
      recipientUid: recipientUid,
      recipientName: recipientName,
    );

/// Wysoki ekran: formularz buduje się w całości, więc testy dotykają pól bez
/// przewijania. Szerokość poniżej progu układu dwukolumnowego.
void useTallScreen(WidgetTester tester, {double width = 800, double height = 9000}) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// Wszystkie rozkazy w bazie, w kolejności wydania.
Future<List<SpecialOrder>> storedOrders(FirebaseFirestore firestore) async {
  final snapshot = await firestore.collection('special_orders').get();
  final orders = [for (final d in snapshot.docs) SpecialOrder.fromFirestore(d.id, d.data())];
  orders.sort((a, b) => a.issuedAt.compareTo(b.issuedAt));
  return orders;
}
