import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/capability.dart';
import 'package:maszynista_metra/models/special_order.dart';
import 'package:maszynista_metra/models/staff_position.dart';
import 'package:maszynista_metra/providers/special_order_provider.dart';
import 'package:maszynista_metra/services/auth_service.dart';
import 'package:maszynista_metra/services/special_order_sync_service.dart';

import 'special_order_fixtures.dart';

void main() {
  late FakeFirebaseFirestore firestore;
  late ScriptedSpecialOrderService service;

  /// Drugi serwis na tej samej bazie — „stan na serwerze" czytany z boku,
  /// bez dotykania liczników i podmian w [service].
  late SpecialOrderSyncService server;
  late MemorySpecialOrderNoticeStore store;
  late DateTime clock;
  late SpecialOrderProvider provider;

  SpecialOrderProvider newProvider() => SpecialOrderProvider(
        service: service,
        now: () => clock,
        noticeStore: store,
      );

  /// Podpięte konto maszynisty `masz1` po pierwszej migawce.
  Future<void> bindDriver() async {
    provider.bind('masz1', 'Jan Kowalski');
    await pumpEventQueue();
  }

  Future<void> revoke(String id, {DateTime? at, String reason = 'pomyłka'}) => server.revoke(
        id,
        byUid: 'dysp1',
        byName: 'Nowak',
        at: at ?? DateTime(2026, 11, 29, 15, 0),
        reason: reason,
      );

  FirebaseException firestoreError(String code) => FirebaseException(plugin: 'cloud_firestore', code: code);

  /// Strumień rozkazów sterowany z testu: provider widzi tylko te migawki,
  /// które test doda — tak sprawdzamy chwile, w których serwer już coś
  /// przyjął, a strumień jeszcze tego nie doniósł (i odwrotnie).
  StreamController<SpecialOrdersSnapshot> scriptStream() {
    final controller = StreamController<SpecialOrdersSnapshot>.broadcast();
    addTearDown(controller.close);
    service.onWatch = (_) => controller.stream;
    return controller;
  }

  /// Konto `masz1` ze sterowanym strumieniem, który pokazał jeden czekający
  /// rozkaz (zapisany też w bazie). Zwraca strumień i id rozkazu.
  Future<(StreamController<SpecialOrdersSnapshot>, String)> bindWithWaitingOrder([SpecialOrder? order]) async {
    final stream = scriptStream();
    final id = await server.issue(order ?? testOrder());
    await bindDriver();
    stream.add(serverSnapshot([(await server.get(id))!]));
    await pumpEventQueue();
    provider.takeEvents();
    return (stream, id);
  }

  setUp(() {
    firestore = FakeFirebaseFirestore();
    service = ScriptedSpecialOrderService(firestore);
    server = SpecialOrderSyncService(firestore: firestore);
    store = MemorySpecialOrderNoticeStore();
    clock = DateTime(2026, 11, 29, 14, 7);
    provider = newProvider();
  });

  tearDown(() => provider.dispose());

  group('nowe rozkazy', () {
    test('rozkaz wydany w trakcie sesji trafia do czekających i daje jedno zdarzenie', () async {
      await bindDriver();
      expect(provider.loading, isFalse);
      expect(provider.orders, isEmpty);

      final id = await service.issue(testOrder());
      await service.issue(testOrder(recipientUid: 'ktos_inny', number: '8'));
      await pumpEventQueue();

      expect(provider.pending.map((o) => o.id), [id]);
      final events = provider.takeEvents();
      expect(events.map((e) => (e.kind, e.order.id)), [(SpecialOrderEventKind.received, id)]);

      // Kolejne migawki (np. inny rozkaz) nie powtarzają zdarzenia.
      await service.issue(testOrder(number: '9', issuedAt: DateTime(2026, 11, 29, 14, 6)));
      await pumpEventQueue();
      expect(provider.takeEvents().map((e) => e.order.number), ['9']);
      expect(provider.takeEvents(), isEmpty);
    });

    test('niepotwierdzony rozkaz zastany przy starcie też się zgłasza; potwierdzony i odwołany dawno — nie', () async {
      final waiting = await service.issue(testOrder(number: '7'));
      final done = await service.issue(testOrder(number: '5', issuedAt: DateTime(2026, 11, 28, 9, 0)));
      await service.acknowledge(done, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 28, 9, 2));
      final oldRevoked = await service.issue(testOrder(number: '4', issuedAt: DateTime(2026, 11, 27, 9, 0)));
      await revoke(oldRevoked, at: DateTime(2026, 11, 27, 10, 0));

      await bindDriver();

      expect(provider.pending.map((o) => o.id), [waiting]);
      expect(provider.orders.map((o) => o.number), ['7', '5', '4'], reason: 'najnowsze pierwsze');
      expect(provider.takeEvents().map((e) => (e.kind, e.order.id)), [(SpecialOrderEventKind.received, waiting)]);
      expect(provider.revocationNotices, isEmpty);
    });

    test('czekające idą w kolejności wydania — najstarszy pierwszy', () async {
      await service.issue(testOrder(number: '8', issuedAt: DateTime(2026, 11, 29, 14, 6)));
      await service.issue(testOrder(number: '7', issuedAt: DateTime(2026, 11, 29, 14, 5)));
      await bindDriver();
      expect(provider.pending.map((o) => o.number), ['7', '8']);
      expect(provider.takeEvents().map((e) => e.order.number), ['7', '8']);
    });
  });

  group('rozkazy zaległe', () {
    test('próg to 12 godzin od wydania', () {
      expect(kSpecialOrderStaleAfter, const Duration(hours: 12));
    });

    test('czekający dłużej niż 12 h jest zaległy: bez zdarzenia „nowy rozkaz", osobno od świeżych', () async {
      // Zegar: 29.11 14:07.
      await service.issue(testOrder(number: '3', orderDate: '2026-11-27', issuedAt: DateTime(2026, 11, 27, 22, 0)));
      await service.issue(testOrder(number: '5', issuedAt: DateTime(2026, 11, 29, 2, 6)));
      // Dokładnie 12 h — jeszcze nie zaległy.
      await service.issue(testOrder(number: '6', issuedAt: DateTime(2026, 11, 29, 2, 7)));
      await service.issue(testOrder(number: '7', issuedAt: DateTime(2026, 11, 29, 14, 5)));

      await bindDriver();

      expect(provider.pending.map((o) => o.number), ['3', '5', '6', '7'], reason: 'zaległy dalej czeka');
      expect(provider.stalePending.map((o) => o.number), ['3', '5']);
      expect(provider.freshPending.map((o) => o.number), ['6', '7']);
      expect(provider.pending.map(provider.isStale), [true, true, false, false]);
      expect(
        provider.takeEvents().map((e) => (e.kind, e.order.number)),
        [(SpecialOrderEventKind.received, '6'), (SpecialOrderEventKind.received, '7')],
        reason: 'zaległy nie jest „nowym rozkazem" — żadnego sygnału',
      );

      // Kolejne migawki też go nie ogłaszają.
      await service.issue(testOrder(recipientUid: 'ktos_inny', number: '9'));
      await pumpEventQueue();
      expect(provider.takeEvents(), isEmpty);
    });

    test('świeży rozkaz staje się zaległy z samym upływem czasu; potwierdzony i odwołany nigdy', () async {
      final waiting = await service.issue(testOrder(number: '7'));
      final done = await service.issue(testOrder(number: '5', issuedAt: DateTime(2026, 11, 29, 9, 0)));
      await service.acknowledge(done, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 9, 2));
      final gone = await service.issue(testOrder(number: '4', issuedAt: DateTime(2026, 11, 29, 9, 0)));
      await revoke(gone, at: DateTime(2026, 11, 29, 9, 5));
      await bindDriver();
      expect(provider.stalePending, isEmpty);

      clock = DateTime(2026, 11, 30, 2, 6);
      expect(provider.stalePending.map((o) => o.id), [waiting]);
      expect(provider.freshPending, isEmpty);
      expect(provider.isStale(provider.byId(done)!), isFalse);
      expect(provider.isStale(provider.byId(gone)!), isFalse);
    });

    test('zaległy rozkaz da się potwierdzić', () async {
      final id = await service.issue(testOrder(orderDate: '2026-11-27', issuedAt: DateTime(2026, 11, 27, 22, 0)));
      await bindDriver();

      expect(await provider.acknowledge(provider.stalePending.single), isTrue);
      await pumpEventQueue();

      expect(provider.pending, isEmpty);
      expect((await server.get(id))!.status, SpecialOrderStatus.acknowledged);
    });
  });

  group('potwierdzenie', () {
    test('zapisuje nazwisko z konta i godzinę z zegara, zdejmuje z czekających', () async {
      final id = await service.issue(testOrder());
      await bindDriver();

      clock = DateTime(2026, 11, 29, 14, 9);
      final accepted = await provider.acknowledge(provider.pending.single);
      await pumpEventQueue();

      expect(accepted, isTrue);
      final doc = (await firestore.collection('special_orders').doc(id).get()).data()!;
      expect(doc['status'], 'acknowledged');
      expect(doc['acknowledgedByName'], 'Jan Kowalski');
      expect((doc['acknowledgedAt'] as Timestamp).toDate(), DateTime(2026, 11, 29, 14, 9));

      expect(provider.pending, isEmpty);
      final order = provider.byId(id)!;
      expect(order.status, SpecialOrderStatus.acknowledged);
      expect(specialOrderLines(order).last, 'Otrzymał: Jan Kowalski, godz. 14:09');
      expect(provider.acknowledgeErrorFor(id), isNull);
      expect(provider.isAcknowledging(id), isFalse);
    });

    test('w toku: rozkaz dalej czeka, drugie dotknięcie nie wysyła drugiego zapisu', () async {
      final (_, id) = await bindWithWaitingOrder();
      final gate = Completer<void>();
      service.onAcknowledge = (real) async {
        await gate.future;
        await real();
      };

      final first = provider.acknowledge(provider.pending.single);
      expect(provider.isAcknowledging(id), isTrue);
      expect(await provider.acknowledge(provider.pending.single), isFalse);
      expect(service.acknowledgeCalls, 1);
      expect(provider.pending.map((o) => o.id), [id]);

      gate.complete();
      expect(await first, isTrue);
      // Serwer przyjął zapis — rozkaz jest potwierdzony od razu, choć
      // strumień jeszcze tego nie doniósł.
      expect(provider.pending, isEmpty);
      expect(provider.isAcknowledging(id), isFalse);
    });

    test('serwer przyjął, strumień jeszcze nie doniósł: ta sama treść z dopisanym „Otrzymał"', () async {
      final issued = SpecialOrder.fromFirestore('', {
        ...testOrder().toFirestore(),
        'station': 'A11',
        'relayedByName': 'Wiśniewski',
        'relayedAt': Timestamp.fromDate(DateTime(2026, 11, 29, 14, 6)),
      });
      final (stream, id) = await bindWithWaitingOrder(issued);

      clock = DateTime(2026, 11, 29, 14, 9);
      expect(await provider.acknowledge(provider.pending.single), isTrue);

      expect(provider.byId(id)!.toFirestore(), {
        ...issued.toFirestore(),
        'status': 'acknowledged',
        'acknowledgedByName': 'Jan Kowalski',
        'acknowledgedAt': Timestamp.fromDate(DateTime(2026, 11, 29, 14, 9)),
      });

      // Gdy strumień dogoni, obowiązuje to, co mówi on.
      await revoke(id);
      stream.add(serverSnapshot([(await server.get(id))!]));
      await pumpEventQueue();
      expect(provider.byId(id)!.status, SpecialOrderStatus.revoked);
    });

    test('brak sieci: błąd z komunikatem, rozkaz NIE jest potwierdzony; ponowienie przechodzi', () async {
      final id = await service.issue(testOrder());
      await bindDriver();
      service.onAcknowledge = (_) async => throw firestoreError('unavailable');

      expect(await provider.acknowledge(provider.pending.single), isFalse);
      await pumpEventQueue();

      expect(provider.pending.map((o) => o.id), [id]);
      expect(provider.acknowledgeErrorFor(id), 'Brak sieci — spróbuj ponownie.');
      expect((await server.get(id))!.status, SpecialOrderStatus.issued);

      service.onAcknowledge = null;
      expect(await provider.acknowledge(provider.pending.single), isTrue);
      await pumpEventQueue();
      expect(provider.pending, isEmpty);
      expect(provider.acknowledgeErrorFor(id), isNull);
    });

    test('limit czasu i „deadline-exceeded": własny komunikat, który nie odsyła do listy rozkazów', () async {
      final (_, id) = await bindWithWaitingOrder();

      for (final error in <Object>[TimeoutException('brak odpowiedzi'), firestoreError('deadline-exceeded')]) {
        service.onAcknowledge = (_) async => throw error;
        expect(await provider.acknowledge(provider.pending.single), isFalse);

        final message = provider.acknowledgeErrorFor(id)!;
        expect(message, kSpecialOrderAckNoResponse);
        expect(message, contains('NIE jest jeszcze potwierdzony'));
        expect(message, contains('ponowienie nie potwierdzi go dwa razy'));
        expect(message, isNot(contains('sprawdź listę')), reason: 'lista pokazuje to samo: „czeka"');
        expect(provider.pending.map((o) => o.id), [id]);
      }

      // Inne błędy zostają przy wspólnych komunikatach.
      expect(describeAcknowledgeError(firestoreError('unavailable')), 'Brak sieci — spróbuj ponownie.');
    });

    test('limit czasu, a zapis jednak doszedł: gdy strumień pokaże potwierdzenie, rozkaz JEST potwierdzony i błąd '
        'znika sam', () async {
      final (stream, id) = await bindWithWaitingOrder();
      // Zapis dochodzi do serwera, ale odpowiedź już nie wraca.
      service.onAcknowledge = (real) async {
        await real();
        throw TimeoutException('brak odpowiedzi');
      };

      expect(await provider.acknowledge(provider.pending.single), isFalse);
      // Strumień jeszcze mówi „czeka" — więc czeka, z możliwością ponowienia.
      expect(provider.pending.map((o) => o.id), [id]);
      expect(provider.acknowledgeErrorFor(id), kSpecialOrderAckNoResponse);

      var notified = 0;
      provider.addListener(() => notified++);
      stream.add(serverSnapshot([(await server.get(id))!]));
      await pumpEventQueue();

      expect(provider.pending, isEmpty, reason: 'strumień pokazuje wyłącznie stan przyjęty przez serwer');
      expect(provider.byId(id)!.status, SpecialOrderStatus.acknowledged);
      expect(provider.byId(id)!.acknowledgedByName, 'Jan Kowalski');
      expect(provider.acknowledgeErrorFor(id), isNull, reason: 'nie ma już czego ponawiać');
      expect(notified, greaterThan(0));
    });

    test('limit czasu, gdy strumień zdążył już pokazać potwierdzenie: to sukces, bez komunikatu o błędzie', () async {
      final (stream, id) = await bindWithWaitingOrder();
      service.onAcknowledge = (real) async {
        await real();
        stream.add(serverSnapshot([(await server.get(id))!]));
        await pumpEventQueue();
        throw TimeoutException('brak odpowiedzi');
      };

      expect(await provider.acknowledge(provider.pending.single), isTrue);
      expect(provider.pending, isEmpty);
      expect(provider.acknowledgeErrorFor(id), isNull);
    });

    test('ponowienie po limicie czasu, gdy pierwsza próba doszła: sukces bez drugiego zapisu', () async {
      final (_, id) = await bindWithWaitingOrder();
      clock = DateTime(2026, 11, 29, 14, 9);
      service.onAcknowledge = (real) async {
        await real();
        throw TimeoutException('brak odpowiedzi');
      };
      expect(await provider.acknowledge(provider.pending.single), isFalse);

      service.onAcknowledge = null;
      clock = DateTime(2026, 11, 29, 14, 12);
      expect(await provider.acknowledge(provider.pending.single), isTrue);

      expect(provider.pending, isEmpty);
      expect(provider.acknowledgeErrorFor(id), isNull);
      expect((await server.get(id))!.acknowledgedAt, DateTime(2026, 11, 29, 14, 9), reason: 'zostaje pierwsza godzina');
    });

    test('rozkaz odwołany, zanim doszło potwierdzenie: bez błędu zapisu, przechodzi w odwołanie', () async {
      final (stream, id) = await bindWithWaitingOrder();
      // Serwer już ma odwołanie; strumień jeszcze go nie doniósł.
      await revoke(id);

      expect(await provider.acknowledge(provider.pending.single), isFalse);

      expect(provider.acknowledgeErrorFor(id), isNull, reason: 'to odwołanie, nie błąd zapisu');
      expect(provider.pending, isEmpty);
      expect(provider.byId(id)!.status, SpecialOrderStatus.revoked);
      expect(provider.revocationNotices.map((o) => (o.id, o.revokedByName, o.revokeReason)), [(id, 'Nowak', 'pomyłka')]);
      expect(provider.takeEvents().map((e) => (e.kind, e.order.id)), [(SpecialOrderEventKind.revoked, id)]);
      expect(service.getFromServer, [true], reason: 'stan rozstrzyga serwer, nie pamięć urządzenia');

      // Strumień donosi to samo — bez drugiej informacji i drugiego sygnału.
      stream.add(serverSnapshot([(await server.get(id))!]));
      await pumpEventQueue();
      expect(provider.revocationNotices, hasLength(1));
      expect(provider.takeEvents(), isEmpty);
    });

    test('rozkaz odwołany, a szczegółów odwołania nie udało się pobrać: prawdziwy komunikat do czasu migawki',
        () async {
      final (stream, id) = await bindWithWaitingOrder();
      await revoke(id);
      service.onGet = (_) async => throw firestoreError('unavailable');

      expect(await provider.acknowledge(provider.pending.single), isFalse);
      expect(provider.acknowledgeErrorFor(id), 'Ten rozkaz został w międzyczasie odwołany — nie obowiązuje.');

      stream.add(serverSnapshot([(await server.get(id))!]));
      await pumpEventQueue();
      expect(provider.acknowledgeErrorFor(id), isNull);
      expect(provider.pending, isEmpty);
      expect(provider.revocationNotices.map((o) => o.id), [id]);
    });

    test('odmowa zapisu, gdy rozkaz naprawdę dalej czeka, zostaje błędem', () async {
      final id = await service.issue(testOrder());
      await bindDriver();
      service.onAcknowledge = (_) async => throw firestoreError('permission-denied');

      expect(await provider.acknowledge(provider.pending.single), isFalse);
      expect(provider.pending.map((o) => o.id), [id]);
      expect(provider.acknowledgeErrorFor(id), 'Brak uprawnień do tej operacji na rozkazie.');
      expect(service.getFromServer, [true]);
    });

    test('odmowa zapisu, bo rozkaz jest już potwierdzony na serwerze: sukces ze stanem z serwera', () async {
      final (_, id) = await bindWithWaitingOrder();
      await server.acknowledge(id, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 14, 6));
      service.onAcknowledge = (_) async => throw firestoreError('permission-denied');

      expect(await provider.acknowledge(provider.pending.single), isTrue);

      expect(provider.acknowledgeErrorFor(id), isNull);
      expect(provider.pending, isEmpty);
      expect(provider.byId(id)!.acknowledgedAt, DateTime(2026, 11, 29, 14, 6));
      expect(service.getFromServer, [true], reason: 'odczyt z pamięci urządzenia powiedziałby „czeka"');
    });

    test('odmowa zapisu, bo wydający właśnie odwołał rozkaz: bez błędu potwierdzenia, jest informacja o odwołaniu',
        () async {
      final id = await service.issue(testOrder());
      await bindDriver();
      final order = provider.pending.single;
      service.onAcknowledge = (_) async {
        await revoke(id);
        throw firestoreError('permission-denied');
      };

      expect(await provider.acknowledge(order), isFalse);
      await pumpEventQueue();

      expect(provider.acknowledgeErrorFor(id), isNull);
      expect(provider.pending, isEmpty);
      expect(provider.revocationNotices.map((o) => o.id), [id]);
    });
  });

  group('odwołanie', () {
    test('potwierdzonego rozkazu: jedno zdarzenie i informacja aż do „Rozumiem"', () async {
      final id = await service.issue(testOrder());
      await bindDriver();
      await provider.acknowledge(provider.pending.single);
      await pumpEventQueue();
      provider.takeEvents();

      await revoke(id);
      await pumpEventQueue();

      final events = provider.takeEvents();
      expect(events.map((e) => (e.kind, e.order.id)), [(SpecialOrderEventKind.revoked, id)]);
      expect(events.single.order.revokeReason, 'pomyłka');
      expect(provider.revocationNotices.map((o) => o.id), [id]);

      // Kolejne migawki nie powtarzają ani zdarzenia, ani informacji.
      await service.issue(testOrder(number: '8', issuedAt: DateTime(2026, 11, 29, 15, 1)));
      await pumpEventQueue();
      expect(provider.takeEvents().where((e) => e.kind == SpecialOrderEventKind.revoked), isEmpty);
      expect(provider.revocationNotices.map((o) => o.id), [id]);

      provider.dismissRevocation(id);
      expect(provider.revocationNotices, isEmpty);
      await service.issue(testOrder(number: '9', issuedAt: DateTime(2026, 11, 29, 15, 2)));
      await pumpEventQueue();
      expect(provider.revocationNotices, isEmpty);
      // Rozkaz zostaje do wglądu.
      expect(provider.byId(id)!.status, SpecialOrderStatus.revoked);
    });

    test('czekającego rozkazu: znika z czekających i daje informację', () async {
      final id = await service.issue(testOrder());
      await bindDriver();
      provider.takeEvents();

      await revoke(id);
      await pumpEventQueue();

      expect(provider.pending, isEmpty);
      expect(provider.revocationNotices.map((o) => o.id), [id]);
      expect(provider.takeEvents().single.kind, SpecialOrderEventKind.revoked);
    });

    test('odwołanie, które przyszło przy zamkniętej aplikacji, pokazuje się po starcie — raz', () async {
      final id = await service.issue(testOrder());
      await service.acknowledge(id, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 14, 7));
      await revoke(id, at: DateTime(2026, 11, 29, 15, 0));
      clock = DateTime(2026, 11, 29, 16, 0);

      await bindDriver();
      expect(provider.revocationNotices.map((o) => o.id), [id]);
      expect(provider.takeEvents().single.kind, SpecialOrderEventKind.revoked);
      provider.dismissRevocation(id);
      await pumpEventQueue();

      // Ponowne uruchomienie aplikacji na tym samym urządzeniu.
      provider.dispose();
      provider = newProvider();
      await bindDriver();
      expect(provider.revocationNotices, isEmpty);
      expect(provider.takeEvents(), isEmpty);
    });
  });

  group('konto', () {
    test('zmiana konta czyści rozkazy, zdarzenia i stan potwierdzania', () async {
      final mine = await service.issue(testOrder());
      await service.issue(testOrder(recipientUid: 'masz2', number: '8'));
      await bindDriver();
      service.onAcknowledge = (_) async => throw firestoreError('unavailable');
      await provider.acknowledge(provider.pending.single);
      expect(provider.acknowledgeErrorFor(mine), isNotNull);

      provider.bind('masz2', 'Adam Nowy');
      // Zaraz po zmianie konta — zanim cokolwiek przyjdzie z sieci — nie ma
      // śladu po rozkazach poprzedniej osoby.
      expect(provider.orders, isEmpty);
      expect(provider.pending, isEmpty);
      expect(provider.takeEvents(), isEmpty);
      expect(provider.acknowledgeErrorFor(mine), isNull);
      expect(provider.loading, isTrue);

      await pumpEventQueue();
      expect(provider.pending.map((o) => o.number), ['8']);
      expect(provider.boundUid, 'masz2');

      service.onAcknowledge = null;
      await provider.acknowledge(provider.pending.single);
      final doc = (await firestore.collection('special_orders').doc(provider.orders.single.id).get()).data()!;
      expect(doc['acknowledgedByName'], 'Adam Nowy');
    });

    test('wylogowanie czyści stan i kończy nasłuch', () async {
      await service.issue(testOrder());
      await bindDriver();
      expect(provider.pending, hasLength(1));

      provider.unbind();
      expect(provider.isBound, isFalse);
      expect(provider.orders, isEmpty);

      await service.issue(testOrder(number: '8'));
      await pumpEventQueue();
      expect(provider.orders, isEmpty);
      expect(provider.takeEvents(), isEmpty);
    });

    test('odpowiedź zapisu z poprzedniego konta nie dotyka nowego', () async {
      await service.issue(testOrder());
      await bindDriver();
      final gate = Completer<void>();
      service.onAcknowledge = (_) => gate.future;
      final inFlight = provider.acknowledge(provider.pending.single);

      provider.bind('masz2', 'Adam Nowy');
      gate.complete();
      expect(await inFlight, isFalse);
      await pumpEventQueue();
      expect(provider.orders, isEmpty);
    });

    test('bindUser: zatwierdzone konto słucha, niezatwierdzone i brak konta — nie', () async {
      await service.issue(testOrder());
      provider.bindUser(AppUser(uid: 'masz1', email: 'a@b.pl', firstName: 'Jan', lastName: 'Kowalski'));
      await pumpEventQueue();
      expect(provider.pending, hasLength(1));

      provider.bindUser(AppUser(uid: 'masz1', email: 'a@b.pl', approved: false));
      expect(provider.isBound, isFalse);

      provider.bindUser(AppUser(uid: 'masz1', email: 'a@b.pl'));
      await pumpEventQueue();
      expect(provider.isBound, isTrue);
      provider.bindUser(null);
      expect(provider.isBound, isFalse);
      expect(provider.orders, isEmpty);
    });

    test('bindUser zapamiętuje, czy konto prowadzi pociągi; rozkaz dla konta bez jazdy i tak przychodzi', () async {
      const dispatcher = UserAccess(position: StaffPosition.dyspozytorMetra);
      expect(dispatcher.can(Capability.drive), isFalse);
      await service.issue(testOrder(recipientUid: 'dysp7'));

      expect(provider.expectsOrders, isFalse, reason: 'bez konta nikt się rozkazów nie spodziewa');
      provider.bindUser(AppUser(uid: 'dysp7', email: 'd@b.pl', access: dispatcher));
      await pumpEventQueue();

      expect(provider.expectsOrders, isFalse);
      expect(provider.pending, hasLength(1), reason: 'rozkaz jest adresowany do osoby, nie do stanowiska');
      expect(provider.takeEvents().single.kind, SpecialOrderEventKind.received);

      // Ta sama osoba dostaje uprawnienie jazdy — bez zrywania nasłuchu.
      var notified = 0;
      provider.addListener(() => notified++);
      provider.bindUser(
        AppUser(
          uid: 'dysp7',
          email: 'd@b.pl',
          access: const UserAccess(position: StaffPosition.dyspozytorMetra, extra: {Capability.drive}),
        ),
      );
      expect(provider.expectsOrders, isTrue);
      await pumpEventQueue();
      expect(notified, greaterThan(0), reason: 'paski bramki muszą się przebudować');
      expect(service.watchCalls, 1);

      provider.bindUser(null);
      expect(provider.expectsOrders, isFalse);
    });

    test('bindUser: maszynista spodziewa się rozkazów', () async {
      provider.bindUser(AppUser(uid: 'masz1', email: 'a@b.pl'));
      await pumpEventQueue();
      expect(provider.expectsOrders, isTrue);
    });

    test('ponowne bind tego samego konta nie zrywa nasłuchu, tylko odświeża nazwisko', () async {
      final id = await service.issue(testOrder());
      await bindDriver();
      provider.bind('masz1', 'Jan Kowalski-Nowak');
      expect(service.watchCalls, 1);
      expect(provider.pending, hasLength(1));

      await provider.acknowledge(provider.pending.single);
      expect((await server.get(id))!.acknowledgedByName, 'Jan Kowalski-Nowak');
    });
  });

  // Testy z licznikami czasu idą przez testWidgets: jego zegar jest sztuczny
  // (tester.pump(czas) przesuwa go bez czekania), a na końcu testu sprawdza,
  // czy nie został żaden nieanulowany Timer.
  group('brak połączenia', () {
    testWidgets('lista z pamięci przy starcie nie ostrzega; po 20 s nieprzerwanie — tak; serwer zdejmuje ostrzeżenie',
        (tester) async {
      final stream = scriptStream();
      provider.bind('masz1', 'Jan Kowalski');
      await tester.pump();
      expect(provider.fromCache, isTrue, reason: 'jeszcze żadnej migawki — serwer niczego nie potwierdził');
      expect(provider.offline, isFalse);

      stream.add(cacheSnapshot([storedOrder('a', testOrder())]));
      await tester.pump();
      expect(provider.loading, isFalse);
      expect(provider.fromCache, isTrue);
      expect(provider.offline, isFalse, reason: 'przy starcie lista bywa z pamięci także przy dobrej sieci');
      expect(provider.pending, hasLength(1), reason: 'rozkaz z pamięci urządzenia też trzeba pokazać');

      var notified = 0;
      provider.addListener(() => notified++);
      await tester.pump(const Duration(seconds: 19));
      expect(provider.offline, isFalse);
      expect(notified, 0);
      await tester.pump(const Duration(seconds: 1));
      expect(provider.offline, isTrue);
      expect(notified, 1);

      stream.add(serverSnapshot([storedOrder('a', testOrder())]));
      await tester.pump();
      expect(provider.offline, isFalse);
      expect(provider.fromCache, isFalse);
    });

    testWidgets('krótkie chwile „z pamięci" się nie sumują', (tester) async {
      final stream = scriptStream();
      provider.bind('masz1', 'Jan Kowalski');
      await tester.pump();

      stream.add(cacheSnapshot(const []));
      await tester.pump(const Duration(seconds: 15));
      stream.add(serverSnapshot(const []));
      await tester.pump();
      stream.add(cacheSnapshot(const []));
      await tester.pump(const Duration(seconds: 15));
      expect(provider.offline, isFalse, reason: 'liczy się czas NIEPRZERWANIE bez serwera');

      await tester.pump(const Duration(seconds: 5));
      expect(provider.offline, isTrue);

      // Kolejne migawki z pamięci nie zdejmują ostrzeżenia.
      stream.add(cacheSnapshot(const []));
      await tester.pump();
      expect(provider.offline, isTrue);

      provider.unbind();
    });

    testWidgets('strumień milczy od podpięcia konta: po 20 s brak połączenia', (tester) async {
      scriptStream();
      provider.bind('masz1', 'Jan Kowalski');
      await tester.pump(const Duration(seconds: 20));

      expect(provider.offline, isTrue);
      expect(provider.fromCache, isTrue);
      expect(provider.orders, isEmpty);

      provider.unbind();
      expect(provider.offline, isFalse);
      expect(provider.fromCache, isFalse);
    });

    testWidgets('wylogowanie i usunięcie providera kończą odliczanie', (tester) async {
      final stream = scriptStream();
      provider.bind('masz1', 'Jan Kowalski');
      await tester.pump();
      stream.add(cacheSnapshot(const []));
      await tester.pump();

      var notified = 0;
      provider.addListener(() => notified++);
      provider.unbind();
      await tester.pump();
      notified = 0;
      await tester.pump(const Duration(seconds: 30));
      expect(provider.offline, isFalse);
      expect(notified, 0);

      provider.bind('masz1', 'Jan Kowalski');
      await tester.pump();
      // Licznik „brak połączenia" właśnie ruszył; gdyby dispose go nie
      // anulował, test padłby na „A Timer is still pending".
      provider.dispose();
      provider = newProvider();
    });
  });

  group('zerwany nasłuch', () {
    testWidgets('błąd strumienia jest widoczny, ponawia się sam i znika po odzyskaniu połączenia', (tester) async {
      var fail = true;
      service.onWatch = (uid) => fail
          ? Stream.error(firestoreError('unavailable'))
          : Stream.value(serverSnapshot([storedOrder('a', testOrder())]));

      provider.bind('masz1', 'Jan Kowalski');
      await tester.pump();
      expect(provider.loading, isFalse);
      expect(provider.streamError, 'Nie udało się połączyć z listą rozkazów szczególnych.');
      expect(provider.orders, isEmpty);

      fail = false;
      await tester.pump(const Duration(seconds: 9));
      expect(provider.streamError, isNotNull);
      expect(service.watchCalls, 1);

      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(provider.streamError, isNull);
      expect(provider.pending, hasLength(1));
      expect(service.watchCalls, 2);
    });

    testWidgets('zerwany nasłuch ma własny komunikat — bez drugiego ostrzeżenia „brak połączenia"', (tester) async {
      service.onWatch = (_) => Stream.error(firestoreError('unavailable'));
      provider.bind('masz1', 'Jan Kowalski');
      await tester.pump();

      // Dłużej niż próg „brak połączenia", z kilkoma ponowieniami po drodze.
      await tester.pump(const Duration(seconds: 25));
      await tester.pump(const Duration(seconds: 25));
      expect(provider.streamError, isNotNull);
      expect(provider.offline, isFalse);
      expect(provider.fromCache, isTrue, reason: 'serwer listy nie potwierdził');
      expect(service.watchCalls, greaterThanOrEqualTo(3));

      provider.unbind();
    });

    test('„Spróbuj ponownie" ponawia od razu, bez czekania na licznik', () async {
      var fail = true;
      service.onWatch = (uid) => fail
          ? Stream.error(firestoreError('permission-denied'))
          : SpecialOrderSyncService(firestore: firestore).watchSnapshotsForRecipient(uid);
      await bindDriver();
      expect(provider.streamError, 'Brak dostępu do rozkazów szczególnych dla tego konta.');

      fail = false;
      provider.retry();
      expect(provider.loading, isTrue);
      await pumpEventQueue();
      expect(provider.streamError, isNull);
      expect(provider.loading, isFalse);
    });
  });

  test('powiadamia słuchaczy o podpięciu konta mikrozadaniem, nie synchronicznie', () async {
    var notified = 0;
    provider.addListener(() => notified++);
    provider.bind('masz1', 'Jan Kowalski');
    expect(notified, 0, reason: 'bind bywa wołany w trakcie budowania drzewa (ProxyProvider)');
    await pumpEventQueue();
    expect(notified, greaterThan(0));
  });
}
