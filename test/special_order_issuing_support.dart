// Wspólne atrapy dla testów wydawania rozkazów (ekran wydawania i tablica).
// Plik nie kończy się na `_test.dart`, więc sam nie jest uruchamiany.
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/data/repositories/shift_repository.dart';
import 'package:maszynista_metra/models/capability.dart';
import 'package:maszynista_metra/models/crew_roster.dart';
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
  String? serviceNumber,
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
      serviceNumber: serviceNumber,
      status: ShiftStatus.active,
      startedAt: DateTime(2026, 11, 29, 5, 40),
    );

/// Aktywne służby bez Firestore: lista do podmiany w trakcie testu,
/// przełącznik „odczyt się nie udaje" i bramka wstrzymująca odpowiedź.
class FakeShiftRepository extends ShiftRepository {
  List<Shift> shifts;
  bool fail;
  int calls = 0;

  /// Ile odczytów szło z pominięciem pamięci urządzenia (`fromServer`).
  int fromServerCalls = 0;

  /// Gdy ustawione, odczyt czeka na ten sygnał (np. lista odświeża się, gdy
  /// wydający patrzy na podsumowanie).
  Completer<void>? gate;

  FakeShiftRepository(this.shifts, {this.fail = false});

  @override
  Future<List<Shift>> getAllActiveShifts({bool fromServer = false}) async {
    calls++;
    if (fromServer) fromServerCalls++;
    final wait = gate;
    if (wait != null) await wait.future;
    if (fail) throw StateError('permission-denied');
    return List.of(shifts);
  }
}

/// Płachty drużyn bez Firebase: test podaje płachtę dla linii i dnia, a
/// także zmienia ją w trakcie (instruktor zmienia numer pociągu).
class FakeRosterSource {
  final Map<String, StreamController<CrewRoster?>> _controllers = {};
  final Map<String, CrewRoster?> _latest = {};
  final List<String> requested = [];

  static String _key(String line, String date) => '$line|$date';

  Stream<CrewRoster?> watch({required String line, required String date}) {
    final key = _key(line, date);
    requested.add(key);
    final controller = _controllers.putIfAbsent(key, () => StreamController<CrewRoster?>.broadcast());
    // Jak Firestore: nowy nasłuch od razu dostaje bieżący stan.
    return Stream<CrewRoster?>.multi((sink) {
      if (_latest.containsKey(key)) sink.add(_latest[key]);
      final sub = controller.stream.listen(sink.add, onError: sink.addError);
      sink.onCancel = sub.cancel;
    });
  }

  void put(CrewRoster? roster, {required String line, String date = kTestToday}) {
    final key = _key(line, date);
    _latest[key] = roster;
    _controllers[key]?.add(roster);
  }

  Future<void> close() async {
    for (final c in _controllers.values) {
      await c.close();
    }
  }
}

/// Płachta z drużynami: numer służbowy maszynisty pierwszej zmiany → kod
/// obieg+pociąg (np. `'05024'`).
CrewRoster testRoster(Map<String, String> trainByServiceNumber, {String line = 'M1', String date = kTestToday}) =>
    CrewRoster(
      line: line,
      date: date,
      teams: [
        for (final (i, e) in trainByServiceNumber.entries.indexed)
          CrewTeam(
            id: 'T$i',
            obiegAndTrain: e.value,
            shift1: ShiftAssignment(machinistName: 'x', machinistEvidenceNumber: e.key),
          ),
      ],
    );

/// Lista rozkazów „z serwera" i „z pamięci urządzenia".
SpecialOrdersSnapshot serverSnapshot(List<SpecialOrder> orders) => SpecialOrdersSnapshot(orders, fromCache: false);
SpecialOrdersSnapshot cacheSnapshot(List<SpecialOrder> orders) => SpecialOrdersSnapshot(orders, fromCache: true);

/// Serwis, któremu wydanie, odwołanie, odczyt i nasłuch dnia można na
/// zawołanie zepsuć, wstrzymać albo podmienić — reszta idzie do prawdziwej
/// logiki na FakeFirebaseFirestore.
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

  /// Identyfikatory, pod którymi kolejne wywołania `issue` próbowały wydać.
  final List<String?> issueIds = [];

  /// Rozkazy, które kolejne wywołania `issue` próbowały wydać.
  final List<SpecialOrder> issueOrders = [];

  final List<Object> revokeErrors = [];
  bool revokeWritesBeforeFailing = false;
  Completer<void>? revokeGate;
  int revokeCalls = 0;

  /// Błędy kolejnych odczytów `get` (zdejmowane z przodu).
  final List<Object> getErrors = [];
  final List<bool> getFromServer = [];

  /// Gdy ustawione, `get` czeka na ten sygnał (sprawdzanie w toku).
  Completer<void>? getGate;

  /// Gdy zwraca strumień — zastępuje nasłuch dnia (`call` = numer wywołania
  /// od zera); `null` = prawdziwy nasłuch na FakeFirebaseFirestore.
  Stream<SpecialOrdersSnapshot>? Function(String date, int call)? dayStream;
  final List<String> watchedDates = [];

  @override
  Future<String> issue(SpecialOrder order, {String? id}) async {
    issueCalls++;
    issueIds.add(id);
    issueOrders.add(order);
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
    final gate = revokeGate;
    if (gate != null) await gate.future;
    if (revokeErrors.isNotEmpty) {
      final error = revokeErrors.removeAt(0);
      if (revokeWritesBeforeFailing) await super.revoke(id, byUid: byUid, byName: byName, at: at, reason: reason);
      throw error;
    }
    return super.revoke(id, byUid: byUid, byName: byName, at: at, reason: reason);
  }

  @override
  Future<SpecialOrder?> get(String id, {bool fromServer = false}) async {
    getFromServer.add(fromServer);
    final gate = getGate;
    if (gate != null) await gate.future;
    if (getErrors.isNotEmpty) throw getErrors.removeAt(0);
    return super.get(id, fromServer: fromServer);
  }

  @override
  Stream<SpecialOrdersSnapshot> watchSnapshotsIssuedOn(String orderDate) {
    final call = watchedDates.length;
    watchedDates.add(orderDate);
    return dayStream?.call(orderDate, call) ?? super.watchSnapshotsIssuedOn(orderDate);
  }
}

/// Serwis, którego nasłuch dnia kontroluje test: kolejne wywołania dostają
/// kolejne strumienie z listy, a po jej wyczerpaniu — prawdziwy nasłuch.
class ScriptedStreamService extends ControllableOrderService {
  ScriptedStreamService(super.firestore, this.streams) {
    dayStream = (date, call) => call < streams.length ? streams[call] : null;
  }

  final List<Stream<SpecialOrdersSnapshot>> streams;

  int get watchCalls => watchedDates.length;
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
