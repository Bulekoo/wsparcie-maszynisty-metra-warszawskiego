import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/special_order.dart';
import 'package:maszynista_metra/models/special_order_template.dart';
import 'package:maszynista_metra/providers/auth_provider.dart';
import 'package:maszynista_metra/providers/special_order_provider.dart';
import 'package:maszynista_metra/services/auth_service.dart';
import 'package:maszynista_metra/services/special_order_sync_service.dart';
import 'package:maszynista_metra/widgets/incoming_special_order_gate.dart';
import 'package:maszynista_metra/widgets/special_order_document.dart';
import 'package:provider/provider.dart';

import 'special_order_fixtures.dart';

const _confirmLabel = 'Potwierdzam treść i odbiór rozkazu';
const _matchesRadio = 'Treść zgodna z podyktowaną przez radio';
const _deferLabel = 'Odłóż — potwierdzę później';
const _fullScreenTitle = 'ROZKAZ DO POTWIERDZENIA';
const _appScreen = 'EKRAN APLIKACJI';

/// FilledButton.icon tworzy prywatną podklasę, więc szukamy po `is`.
Finder _filledButton(String label) =>
    find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w is FilledButton));

bool _enabled(WidgetTester tester, String label) => tester.widget<FilledButton>(_filledButton(label)).onPressed != null;

void main() {
  late FakeFirebaseFirestore firestore;
  late ScriptedSpecialOrderService service;
  late SpecialOrderProvider provider;
  late List<SpecialOrderEvent> alerts;
  late DateTime clock;

  setUp(() {
    firestore = FakeFirebaseFirestore();
    service = ScriptedSpecialOrderService(firestore);
    clock = DateTime(2026, 11, 29, 14, 7);
    provider = SpecialOrderProvider(
      service: service,
      now: () => clock,
      noticeStore: MemorySpecialOrderNoticeStore(),
    );
    alerts = [];
  });

  tearDown(() => provider.dispose());

  /// Aplikacja z bramką wpiętą tak, jak w main.dart: nad nawigatorem.
  /// Widok szerszy niż telefon: czcionka testowa ma znaki o szerokości równej
  /// wysokości, więc nagłówek wspólnego dokumentu (tytuł + znacznik stanu)
  /// nie mieści się w niej na 400 px, choć prawdziwą czcionką się mieści.
  Future<void> pumpApp(WidgetTester tester, {bool bind = true}) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (bind) provider.bind('masz1', 'Jan Kowalski');
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => IncomingSpecialOrderGate(provider: provider, alert: alerts.add, child: child!),
        home: const Scaffold(body: Center(child: Text(_appScreen))),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tickAndConfirm(WidgetTester tester, {String label = _confirmLabel}) async {
    if (!_enabled(tester, label)) {
      await tester.ensureVisible(find.text(_matchesRadio));
      await tester.tap(find.text(_matchesRadio));
      await tester.pump();
    }
    await tester.ensureVisible(_filledButton(label));
    await tester.tap(_filledButton(label));
    await tester.pump();
  }

  Future<void> revoke(String id) => service.revoke(
        id,
        byUid: 'dysp1',
        byName: 'Nowak',
        at: DateTime(2026, 11, 29, 15, 0),
        reason: 'pomyłka',
      );

  Future<Map<String, dynamic>> doc(String id) async =>
      (await firestore.collection('special_orders').doc(id).get()).data()!;

  testWidgets('niepotwierdzony rozkaz zastany przy starcie staje na pełnym ekranie, z jednym sygnałem', (tester) async {
    await service.issue(testOrder());
    await pumpApp(tester);

    expect(find.text(_fullScreenTitle), findsOneWidget);
    expect(find.text('S nr 7 · pociąg 5/23'), findsOneWidget);
    // Treść wyłącznie przez wspólny dokument, w powiększeniu.
    final document = tester.widget<SpecialOrderDocument>(find.byType(SpecialOrderDocument));
    expect(document.textScale, 1.25);
    expect(document.order.number, '7');
    expect(find.text('ROZKAZ SZCZEGÓLNY „S" nr 7'), findsOneWidget);
    // Duży przycisk potwierdzenia i „Odłóż" w zasięgu kciuka.
    expect(tester.getSize(_filledButton(_confirmLabel)).height, greaterThanOrEqualTo(64));
    expect(find.text(_deferLabel), findsOneWidget);
    // Ekran pod spodem jest zasłonięty i nie reaguje na dotyk.
    expect(find.text(_appScreen).hitTestable(), findsNothing);
    // Jeden rozkaz — bez licznika.
    expect(find.textContaining('Rozkaz 1 z'), findsNothing);

    expect(alerts.map((e) => e.kind), [SpecialOrderEventKind.received]);
    // Przebudowania i kolejne migawki nie powtarzają sygnału.
    await service.issue(testOrder(recipientUid: 'ktos_inny', number: '8'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => IncomingSpecialOrderGate(provider: provider, alert: alerts.add, child: child!),
        home: const Scaffold(body: Center(child: Text(_appScreen))),
      ),
    );
    await tester.pumpAndSettle();
    expect(alerts, hasLength(1));
  });

  testWidgets('rozkaz wydany w trakcie pracy przykrywa dowolny ekran aplikacji — także otwarty później', (tester) async {
    await pumpApp(tester);
    expect(find.text(_fullScreenTitle), findsNothing);
    expect(find.text(_appScreen).hitTestable(), findsOneWidget);

    // Maszynista przeszedł na inny ekran (np. zegar punktualności).
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('ZEGAR')))));
    await tester.pumpAndSettle();
    expect(find.text('ZEGAR').hitTestable(), findsOneWidget);

    await service.issue(testOrder());
    await tester.pumpAndSettle();

    expect(find.text(_fullScreenTitle), findsOneWidget);
    expect(find.text('ZEGAR').hitTestable(), findsNothing);
    expect(alerts.single.order.number, '7');
  });

  testWidgets('potwierdzić można dopiero po zaznaczeniu zgodności z radiem', (tester) async {
    final id = await service.issue(testOrder());
    await pumpApp(tester);

    expect(_enabled(tester, _confirmLabel), isFalse);
    await tester.tap(_filledButton(_confirmLabel));
    await tester.pumpAndSettle();
    expect((await doc(id))['status'], 'issued');
    expect(service.acknowledgeCalls, 0);
    expect(find.text('Najpierw zaznacz, że treść zgadza się z podyktowaną przez radio.'), findsOneWidget);

    await tester.tap(find.text(_matchesRadio));
    await tester.pump();
    expect(_enabled(tester, _confirmLabel), isTrue);
    // Pole wyboru ma cel dotyku na miarę kabiny.
    expect(tester.getSize(find.byType(CheckboxListTile)).height, greaterThanOrEqualTo(56));
  });

  testWidgets('potwierdzenie zapisuje nazwisko i godzinę, po czym zamyka pełny ekran', (tester) async {
    final id = await service.issue(testOrder());
    await pumpApp(tester);

    clock = DateTime(2026, 11, 29, 14, 9);
    await tickAndConfirm(tester);
    await tester.pumpAndSettle();

    final saved = await doc(id);
    expect(saved['status'], 'acknowledged');
    expect(saved['acknowledgedByName'], 'Jan Kowalski');
    expect((saved['acknowledgedAt'] as Timestamp).toDate(), DateTime(2026, 11, 29, 14, 9));

    expect(find.text(_fullScreenTitle), findsNothing);
    expect(find.textContaining('Niepotwierdzony rozkaz'), findsNothing);
    expect(find.text(_appScreen).hitTestable(), findsOneWidget);
  });

  testWidgets('zapis w toku: przycisk mówi, że zapisuje, i nie da się go nacisnąć drugi raz', (tester) async {
    await service.issue(testOrder());
    await pumpApp(tester);
    final gate = Completer<void>();
    service.onAcknowledge = (real) async {
      await gate.future;
      await real();
    };

    await tickAndConfirm(tester);

    expect(find.text('Zapisuję potwierdzenie…'), findsOneWidget);
    expect(_enabled(tester, 'Zapisuję potwierdzenie…'), isFalse);
    expect(find.text(_fullScreenTitle), findsOneWidget, reason: 'dopóki serwer nie odpowie, rozkaz czeka');

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text(_fullScreenTitle), findsNothing);
    expect(service.acknowledgeCalls, 1);
  });

  testWidgets('błąd zapisu nie udaje sukcesu: komunikat, „Spróbuj ponownie", rozkaz dalej czeka', (tester) async {
    final id = await service.issue(testOrder());
    await pumpApp(tester);
    // Jak Firestore bez sieci: własny zapis od razu widać w strumieniu, ale
    // serwer go nie przyjął.
    service.onAcknowledge = (real) async {
      await real();
      throw TimeoutException('brak odpowiedzi');
    };

    await tickAndConfirm(tester);
    await tester.pumpAndSettle();

    expect(find.text(_fullScreenTitle), findsOneWidget);
    expect(find.text('Rozkaz NIE jest potwierdzony'), findsOneWidget);
    expect(find.text(describeSpecialOrderError(TimeoutException('x'))), findsOneWidget);
    expect(find.text(_confirmLabel), findsNothing);
    // Dokument nie pokazuje „Otrzymał …, godz." — tylko „czeka na potwierdzenie".
    expect(find.text('Otrzymał: Kowalski — czeka na potwierdzenie'), findsOneWidget);
    expect(find.byType(SpecialOrderStatusChip), findsOneWidget);
    expect(tester.widget<SpecialOrderStatusChip>(find.byType(SpecialOrderStatusChip)).status, SpecialOrderStatus.issued);

    // Ponowienie: zapis jednak doszedł wcześniej (reguły odrzucają drugi) —
    // bramka zamyka się bez mylącego „brak uprawnień".
    service.onAcknowledge = (_) async => throw FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
    await tickAndConfirm(tester, label: 'Spróbuj ponownie');
    await tester.pumpAndSettle();
    expect(find.text(_fullScreenTitle), findsNothing);
    expect((await doc(id))['status'], 'acknowledged');
  });

  testWidgets('brak sieci: po błędzie ponowienie zapisuje i dopiero wtedy zamyka', (tester) async {
    final id = await service.issue(testOrder());
    await pumpApp(tester);
    service.onAcknowledge = (_) async => throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');

    await tickAndConfirm(tester);
    await tester.pumpAndSettle();
    expect(find.text('Brak sieci — spróbuj ponownie.'), findsOneWidget);
    expect((await doc(id))['status'], 'issued');
    expect(find.text(_fullScreenTitle), findsOneWidget);

    service.onAcknowledge = null;
    await tickAndConfirm(tester, label: 'Spróbuj ponownie');
    await tester.pumpAndSettle();
    expect((await doc(id))['status'], 'acknowledged');
    expect(find.text(_fullScreenTitle), findsNothing);
  });

  testWidgets('„Odłóż" zostawia stały pasek; dotknięcie paska wraca do rozkazu', (tester) async {
    final id = await service.issue(testOrder());
    await pumpApp(tester);

    await tester.tap(find.text(_deferLabel));
    await tester.pumpAndSettle();

    expect(find.text(_fullScreenTitle), findsNothing);
    final bar = find.text('Niepotwierdzony rozkaz S nr 7 — dotknij');
    expect(bar, findsOneWidget);
    expect(tester.getSize(find.byKey(const ValueKey('special-orders-deferred-bar'))).height, greaterThanOrEqualTo(48));
    expect(find.text(_appScreen).hitTestable(), findsOneWidget);
    expect((await doc(id))['status'], 'issued', reason: 'odłożenie niczego nie potwierdza');

    // Pasek zostaje także na ekranach otwieranych później.
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('ZEGAR')))));
    await tester.pumpAndSettle();
    expect(bar, findsOneWidget);
    expect(tester.getTopLeft(bar).dy, lessThan(tester.getTopLeft(find.text('ZEGAR')).dy));

    await tester.tap(bar);
    await tester.pumpAndSettle();
    expect(find.text(_fullScreenTitle), findsOneWidget);
    expect(bar, findsNothing);

    await tickAndConfirm(tester);
    await tester.pumpAndSettle();
    expect(find.text(_fullScreenTitle), findsNothing);
    expect(bar, findsNothing);
    expect((await doc(id))['status'], 'acknowledged');
  });

  testWidgets('pasek odłożonego rozkazu znika po jego odwołaniu, a odwołanie jest ogłaszane', (tester) async {
    final id = await service.issue(testOrder());
    await pumpApp(tester);
    await tester.tap(find.text(_deferLabel));
    await tester.pumpAndSettle();

    await revoke(id);
    await tester.pumpAndSettle();

    expect(find.textContaining('Niepotwierdzony rozkaz'), findsNothing);
    expect(find.text('Rozkaz S nr 7 został ODWOŁANY'), findsOneWidget);
  });

  testWidgets('dwa rozkazy idą po kolei, w kolejności wydania, z licznikiem', (tester) async {
    final first = await service.issue(testOrder(number: '7', issuedAt: DateTime(2026, 11, 29, 14, 5)));
    final second = await service.issue(
      testOrder(kind: SpecialOrderKind.o, number: '3', issuedAt: DateTime(2026, 11, 29, 14, 6)),
    );
    await pumpApp(tester);

    expect(find.text('Rozkaz 1 z 2'), findsOneWidget);
    expect(find.text('S nr 7 · pociąg 5/23'), findsOneWidget);
    expect(find.byType(SpecialOrderDocument), findsOneWidget, reason: 'jeden rozkaz naraz');

    await tickAndConfirm(tester);
    await tester.pumpAndSettle();

    expect((await doc(first))['status'], 'acknowledged');
    expect((await doc(second))['status'], 'issued');
    expect(find.text('Rozkaz 2 z 2'), findsOneWidget);
    expect(find.text('O nr 3 · pociąg 5/23'), findsOneWidget);
    // Zaznaczenie zgodności nie przechodzi na następny rozkaz.
    expect(_enabled(tester, _confirmLabel), isFalse);

    await tickAndConfirm(tester);
    await tester.pumpAndSettle();
    expect((await doc(second))['status'], 'acknowledged');
    expect(find.text(_fullScreenTitle), findsNothing);
    expect(alerts.map((e) => e.order.number), ['7', '3']);
  });

  testWidgets('odłożenie pierwszego pokazuje drugi; pasek wymienia oba odłożone', (tester) async {
    await service.issue(testOrder(number: '7', issuedAt: DateTime(2026, 11, 29, 14, 5)));
    await service.issue(testOrder(kind: SpecialOrderKind.o, number: '3', issuedAt: DateTime(2026, 11, 29, 14, 6)));
    await pumpApp(tester);

    await tester.tap(find.text(_deferLabel));
    await tester.pumpAndSettle();
    expect(find.text('O nr 3 · pociąg 5/23'), findsOneWidget);
    expect(find.text('Rozkaz 2 z 2'), findsOneWidget);

    await tester.tap(find.text(_deferLabel));
    await tester.pumpAndSettle();
    expect(find.text(_fullScreenTitle), findsNothing);
    expect(find.text('Niepotwierdzone rozkazy: 2 (S nr 7, O nr 3) — dotknij'), findsOneWidget);

    await tester.tap(find.textContaining('Niepotwierdzone rozkazy'));
    await tester.pumpAndSettle();
    expect(find.text('S nr 7 · pociąg 5/23'), findsOneWidget);
    expect(find.text('Rozkaz 1 z 2'), findsOneWidget);
  });

  testWidgets('odwołanie potwierdzonego rozkazu: jednorazowa informacja z godziną, osobą i powodem', (tester) async {
    final id = await service.issue(testOrder());
    await pumpApp(tester);
    await tickAndConfirm(tester);
    await tester.pumpAndSettle();
    alerts.clear();

    await revoke(id);
    await tester.pumpAndSettle();

    expect(find.text('ROZKAZ ODWOŁANY'), findsOneWidget);
    expect(find.text('Rozkaz S nr 7 został ODWOŁANY'), findsOneWidget);
    expect(find.text('Godz. 15:00'), findsOneWidget);
    expect(find.text('Odwołał: Nowak'), findsOneWidget);
    expect(find.text('Powód: pomyłka'), findsOneWidget);
    expect(tester.widget<SpecialOrderDocument>(find.byType(SpecialOrderDocument)).order.status,
        SpecialOrderStatus.revoked);
    expect(find.text(_appScreen).hitTestable(), findsNothing);
    expect(tester.getSize(_filledButton('Rozumiem')).height, greaterThanOrEqualTo(64));
    expect(alerts.map((e) => e.kind), [SpecialOrderEventKind.revoked]);

    await tester.tap(_filledButton('Rozumiem'));
    await tester.pumpAndSettle();
    expect(find.text('ROZKAZ ODWOŁANY'), findsNothing);
    expect(find.text(_appScreen).hitTestable(), findsOneWidget);

    // Kolejne migawki nie przywracają informacji ani sygnału.
    await service.issue(testOrder(recipientUid: 'ktos_inny', number: '9'));
    await tester.pumpAndSettle();
    expect(find.text('ROZKAZ ODWOŁANY'), findsNothing);
    expect(alerts, hasLength(1));
  });

  testWidgets('odwołanie rozkazu stojącego na pełnym ekranie zastępuje go informacją o odwołaniu', (tester) async {
    final id = await service.issue(testOrder());
    await pumpApp(tester);
    expect(find.text(_fullScreenTitle), findsOneWidget);

    await revoke(id);
    await tester.pumpAndSettle();

    expect(find.text(_fullScreenTitle), findsNothing);
    expect(find.text(_confirmLabel), findsNothing, reason: 'odwołanego rozkazu nie da się potwierdzić');
    expect(find.text('Rozkaz S nr 7 został ODWOŁANY'), findsOneWidget);

    await tester.tap(_filledButton('Rozumiem'));
    await tester.pumpAndSettle();
    expect(find.text(_appScreen).hitTestable(), findsOneWidget);
    expect(find.textContaining('Niepotwierdzony rozkaz'), findsNothing);
  });

  testWidgets('odwołanie ma pierwszeństwo przed czekającym rozkazem; potem wraca czekający', (tester) async {
    final old = await service.issue(testOrder(number: '5', issuedAt: DateTime(2026, 11, 29, 13, 0)));
    await service.acknowledge(old, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 13, 2));
    await pumpApp(tester);

    await service.issue(testOrder(number: '7'));
    await revoke(old);
    await tester.pumpAndSettle();

    expect(find.text('Rozkaz S nr 5 został ODWOŁANY'), findsOneWidget);
    expect(find.text(_fullScreenTitle), findsNothing);

    await tester.tap(_filledButton('Rozumiem'));
    await tester.pumpAndSettle();
    expect(find.text(_fullScreenTitle), findsOneWidget);
    expect(find.text('S nr 7 · pociąg 5/23'), findsOneWidget);
  });

  testWidgets('zerwany nasłuch rozkazów widać na górze każdego ekranu; dotknięcie ponawia', (tester) async {
    var fail = true;
    service.onWatch = (uid) => fail
        ? Stream.error(FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'))
        : SpecialOrderSyncService(firestore: firestore).watchForRecipient(uid);
    await service.issue(testOrder());
    await pumpApp(tester);

    final bar = find.text('Rozkazy szczególne nie odświeżają się — dotknij, aby ponowić');
    expect(bar, findsOneWidget);
    expect(find.text(_fullScreenTitle), findsNothing);

    fail = false;
    await tester.tap(bar);
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    expect(find.text(_fullScreenTitle), findsOneWidget);
  });

  testWidgets('wylogowanie zdejmuje pełny ekran i pasek poprzedniej osoby', (tester) async {
    await service.issue(testOrder());
    await pumpApp(tester);
    expect(find.text(_fullScreenTitle), findsOneWidget);

    provider.unbind();
    await tester.pumpAndSettle();
    expect(find.text(_fullScreenTitle), findsNothing);
    expect(find.text(_appScreen).hitTestable(), findsOneWidget);
  });

  testWidgets('długi rozkaz: przycisk potwierdzenia leży pod treścią, a „Odłóż" i podpowiedź są stale widoczne',
      (tester) async {
    await service.issue(
      testOrder(
        kind: SpecialOrderKind.o,
        number: '3',
        clauses: [
          SpecialOrderClause.fromTemplate(kSpecialOrderTemplateO, 'o1f', rows: [
            for (var i = 0; i < 14; i++)
              {'miejsce': 'na szlaku A$i–A${i + 1}', 'od': '$i,1', 'do': '$i,4', 'predkosc': '30', 'powod': 'prace'},
          ]),
        ],
      ),
    );
    await pumpApp(tester);

    expect(find.text(_confirmLabel).hitTestable(), findsNothing, reason: 'najpierw trzeba przejść przez treść');
    expect(find.text(_deferLabel).hitTestable(), findsOneWidget);
    expect(find.text('Potwierdzenie jest pod treścią rozkazu — przewiń w dół'), findsOneWidget);

    await tester.ensureVisible(_filledButton(_confirmLabel));
    await tester.pumpAndSettle();
    expect(find.text(_confirmLabel).hitTestable(), findsOneWidget);
    expect(find.text('Potwierdzenie jest pod treścią rozkazu — przewiń w dół'), findsNothing);
  });

  testWidgets('wpięcie z main.dart: provider podpinany z AuthProvider, bramka bierze go z drzewa', (tester) async {
    final mockUser = MockUser(uid: 'masz1', email: 'konto@example.com');
    await firestore.collection('users').doc('masz1').set({
      'email': mockUser.email,
      'firstName': 'Jan',
      'lastName': 'Kowalski',
      'role': 'maszynista',
    });
    final mockAuth = MockFirebaseAuth(signedIn: true, mockUser: mockUser);
    final auth = AuthProvider(authService: AuthService(auth: mockAuth, firestore: firestore));
    addTearDown(auth.dispose);
    final id = await service.issue(testOrder());

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>.value(value: auth),
          ChangeNotifierProxyProvider<AuthProvider, SpecialOrderProvider>(
            lazy: false,
            create: (_) => SpecialOrderProvider(
              service: service,
              now: () => clock,
              noticeStore: MemorySpecialOrderNoticeStore(),
            ),
            update: (_, auth, orders) => orders!..bindUser(auth.appUser),
          ),
        ],
        child: MaterialApp(
          builder: (context, child) => IncomingSpecialOrderGate(alert: alerts.add, child: child!),
          home: const Scaffold(body: Center(child: Text(_appScreen))),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text(_fullScreenTitle), findsOneWidget);
    await tickAndConfirm(tester);
    await tester.pumpAndSettle();
    expect((await doc(id))['acknowledgedByName'], 'Jan Kowalski');
    expect(find.text(_fullScreenTitle), findsNothing);

    // Wylogowanie: następny rozkaz dla tego konta nie wyskakuje na ekranie logowania.
    await auth.signOut();
    await tester.pumpAndSettle();
    await service.issue(testOrder(number: '8'));
    await tester.pumpAndSettle();
    expect(find.text(_fullScreenTitle), findsNothing);
  });

  group('treść powiadomienia', () {
    test('nowy rozkaz: co to za rozkaz, dla którego pociągu, kto i kiedy wydał', () {
      final text = specialOrderAlertText(SpecialOrderEvent(SpecialOrderEventKind.received, testOrder()));
      expect(text.title, 'Rozkaz S nr 7 — potwierdź odbiór');
      expect(text.body, 'Pociąg 5/23. Wydał: Nowak, godz. 14:05.');
    });

    test('odwołanie: kto, kiedy i dlaczego', () {
      final revoked = SpecialOrder.fromFirestore('x', {
        ...testOrder().toFirestore(),
        'status': 'revoked',
        'revokedByName': 'Nowak',
        'revokedAt': Timestamp.fromDate(DateTime(2026, 11, 29, 15, 0)),
        'revokeReason': 'pomyłka',
      });
      final text = specialOrderAlertText(SpecialOrderEvent(SpecialOrderEventKind.revoked, revoked));
      expect(text.title, 'Rozkaz S nr 7 ODWOŁANY');
      expect(text.body, 'Odwołał: Nowak, godz. 15:00. Powód: pomyłka');
    });
  });
}
