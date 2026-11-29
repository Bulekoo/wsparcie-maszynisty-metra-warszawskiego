import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/special_order.dart';
import 'package:maszynista_metra/providers/special_order_provider.dart';
import 'package:maszynista_metra/services/auth_service.dart';
import 'package:maszynista_metra/services/special_order_sync_service.dart';

import 'special_order_fixtures.dart';

void main() {
  late FakeFirebaseFirestore firestore;
  late ScriptedSpecialOrderService service;
  late MemorySpecialOrderNoticeStore store;
  late DateTime clock;
  late SpecialOrderProvider provider;

  SpecialOrderProvider newProvider({Duration retryDelay = const Duration(seconds: 10)}) => SpecialOrderProvider(
        service: service,
        now: () => clock,
        noticeStore: store,
        streamRetryDelay: retryDelay,
      );

  /// Podpięte konto maszynisty `masz1` po pierwszej migawce.
  Future<void> bindDriver() async {
    provider.bind('masz1', 'Jan Kowalski');
    await pumpEventQueue();
  }

  Future<void> revoke(String id, {DateTime? at, String reason = 'pomyłka'}) => service.revoke(
        id,
        byUid: 'dysp1',
        byName: 'Nowak',
        at: at ?? DateTime(2026, 11, 29, 15, 0),
        reason: reason,
      );

  FirebaseException firestoreError(String code) => FirebaseException(plugin: 'cloud_firestore', code: code);

  setUp(() {
    firestore = FakeFirebaseFirestore();
    service = ScriptedSpecialOrderService(firestore);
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
      final id = await service.issue(testOrder());
      await bindDriver();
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
      // Serwer przyjął zapis — rozkaz jest potwierdzony od razu, nie dopiero
      // po następnej migawce strumienia.
      expect(provider.pending, isEmpty);
      expect(provider.isAcknowledging(id), isFalse);
    });

    test('brak sieci: błąd z komunikatem, rozkaz NIE jest potwierdzony; ponowienie przechodzi', () async {
      final id = await service.issue(testOrder());
      await bindDriver();
      service.onAcknowledge = (_) async => throw firestoreError('unavailable');

      expect(await provider.acknowledge(provider.pending.single), isFalse);
      await pumpEventQueue();

      expect(provider.pending.map((o) => o.id), [id]);
      expect(provider.acknowledgeErrorFor(id), 'Brak sieci — spróbuj ponownie.');
      expect((await service.get(id))!.status, SpecialOrderStatus.issued);

      service.onAcknowledge = null;
      expect(await provider.acknowledge(provider.pending.single), isTrue);
      await pumpEventQueue();
      expect(provider.pending, isEmpty);
      expect(provider.acknowledgeErrorFor(id), isNull);
    });

    test('limit czasu, a strumień już pokazuje własny zapis: rozkaz dalej czeka, bo serwer go nie przyjął', () async {
      final id = await service.issue(testOrder());
      await bindDriver();
      // Tak zachowuje się Firestore bez sieci: lokalny zapis od razu widać w
      // strumieniu, a odpowiedź serwera nie przychodzi.
      service.onAcknowledge = (real) async {
        await real();
        throw TimeoutException('brak odpowiedzi');
      };

      expect(await provider.acknowledge(provider.pending.single), isFalse);
      await pumpEventQueue();

      expect(provider.pending.map((o) => o.id), [id], reason: 'strumień mówi „potwierdzony", ale serwer milczy');
      expect(provider.byId(id)!.acknowledgedAt, isNull);
      expect(provider.acknowledgeErrorFor(id), describeSpecialOrderError(TimeoutException('x')));

      // Ponowienie: reguły odrzucają drugie potwierdzenie, bo pierwsze jednak
      // doszło — to sukces, nie „brak uprawnień".
      service.onAcknowledge = (_) async => throw firestoreError('permission-denied');
      expect(await provider.acknowledge(provider.pending.single), isTrue);
      await pumpEventQueue();
      expect(provider.pending, isEmpty);
      expect(provider.acknowledgeErrorFor(id), isNull);
      expect(provider.byId(id)!.acknowledgedByName, 'Jan Kowalski');
    });

    test('odmowa zapisu, gdy rozkaz naprawdę dalej czeka, zostaje błędem', () async {
      final id = await service.issue(testOrder());
      await bindDriver();
      service.onAcknowledge = (_) async => throw firestoreError('permission-denied');

      expect(await provider.acknowledge(provider.pending.single), isFalse);
      expect(provider.pending.map((o) => o.id), [id]);
      expect(provider.acknowledgeErrorFor(id), 'Brak uprawnień do tej operacji na rozkazie.');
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

    test('ponowne bind tego samego konta nie zrywa nasłuchu, tylko odświeża nazwisko', () async {
      final id = await service.issue(testOrder());
      await bindDriver();
      provider.bind('masz1', 'Jan Kowalski-Nowak');
      expect(service.watchCalls, 1);
      expect(provider.pending, hasLength(1));

      await provider.acknowledge(provider.pending.single);
      expect((await service.get(id))!.acknowledgedByName, 'Jan Kowalski-Nowak');
    });
  });

  group('zerwany nasłuch', () {
    test('błąd strumienia jest widoczny, ponawia się sam i znika po odzyskaniu połączenia', () async {
      provider.dispose();
      provider = newProvider(retryDelay: const Duration(milliseconds: 20));
      await service.issue(testOrder());
      var fail = true;
      service.onWatch = (uid) => fail
          ? Stream.error(firestoreError('unavailable'))
          : SpecialOrderSyncService(firestore: firestore).watchForRecipient(uid);

      await bindDriver();
      expect(provider.loading, isFalse);
      expect(provider.streamError, 'Nie udało się połączyć z listą rozkazów szczególnych.');
      expect(provider.orders, isEmpty);

      fail = false;
      await Future<void>.delayed(const Duration(milliseconds: 60));
      await pumpEventQueue();
      expect(provider.streamError, isNull);
      expect(provider.pending, hasLength(1));
      expect(service.watchCalls, greaterThanOrEqualTo(2));
    });

    test('„Spróbuj ponownie" ponawia od razu, bez czekania na licznik', () async {
      var fail = true;
      service.onWatch = (uid) => fail
          ? Stream.error(firestoreError('permission-denied'))
          : SpecialOrderSyncService(firestore: firestore).watchForRecipient(uid);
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
