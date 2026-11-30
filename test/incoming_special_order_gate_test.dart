import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
const _deferNotYet = 'Odłóż (za chwilę)';
const _understood = 'Rozumiem';
const _understoodNotYet = 'Rozumiem (za chwilę)';
const _fullScreenTitle = 'ROZKAZ DO POTWIERDZENIA';
const _revokedTitle = 'ROZKAZ ODWOŁANY';
const _staleTitle = 'ZALEGŁY ROZKAZ — NIEPOTWIERDZONY';
const _offlineBar = 'Brak połączenia — nowe rozkazy mogą nie docierać';
const _streamErrorBar = 'Rozkazy szczególne nie odświeżają się — dotknij, aby ponowić';
const _appScreen = 'EKRAN APLIKACJI';

/// FilledButton.icon tworzy prywatną podklasę, więc szukamy po `is`.
Finder _filledButton(String label) =>
    find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w is FilledButton));

Finder _outlinedButton(String label) =>
    find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w is OutlinedButton));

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

  Widget app({
    ValueNotifier<bool>? covering,
    Duration armDelay = kSpecialOrderArmDelay,
    Duration reminderInterval = kSpecialOrderReminderInterval,
  }) =>
      MaterialApp(
        builder: (context, child) => IncomingSpecialOrderGate(
          provider: provider,
          alert: alerts.add,
          covering: covering,
          armDelay: armDelay,
          reminderInterval: reminderInterval,
          child: child!,
        ),
        home: const Scaffold(body: Center(child: Text(_appScreen))),
      );

  /// Mija zwłoka, po której działają „Odłóż" i „Rozumiem" — maszynista
  /// patrzy na stronę dłużej niż sekundę.
  Future<void> arm(WidgetTester tester) => tester.pump(kSpecialOrderArmDelay);

  /// Aplikacja z bramką wpiętą tak, jak w main.dart: nad nawigatorem.
  /// Widok szerszy niż telefon: czcionka testowa ma znaki o szerokości równej
  /// wysokości, więc nagłówek wspólnego dokumentu (tytuł + znacznik stanu)
  /// nie mieści się w niej na 400 px, choć prawdziwą czcionką się mieści.
  ///
  /// Z [armed] = false test zaczyna w pierwszych klatkach strony, zanim
  /// przyciski „Odłóż" / „Rozumiem" zaczną działać.
  Future<void> pumpApp(
    WidgetTester tester, {
    bool bind = true,
    bool armed = true,
    ValueNotifier<bool>? covering,
    Duration armDelay = kSpecialOrderArmDelay,
    Duration reminderInterval = kSpecialOrderReminderInterval,
  }) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (bind) provider.bind('masz1', 'Jan Kowalski');
    await tester.pumpWidget(app(covering: covering, armDelay: armDelay, reminderInterval: reminderInterval));
    await tester.pumpAndSettle();
    if (armed) await arm(tester);
  }

  /// Krótkie klatki, aż [finder] coś znajdzie — bez przeczekania zwłoki
  /// uzbrojenia (pumpAndSettle potrafi zjeść jej sporą część).
  Future<void> pumpUntilFound(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 20 && finder.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(finder, findsWidgets);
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

  /// Strumień rozkazów sterowany z testu (lista z pamięci urządzenia,
  /// milczący serwer). Rozgłoszeniowy — migawki dodawaj po podpięciu konta.
  StreamController<SpecialOrdersSnapshot> scriptStream() {
    final controller = StreamController<SpecialOrdersSnapshot>.broadcast();
    addTearDown(controller.close);
    service.onWatch = (_) => controller.stream;
    return controller;
  }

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
    expect(tester.getSize(_outlinedButton(_deferLabel)).height, greaterThanOrEqualTo(56));
    // Ekran pod spodem jest zasłonięty i nie reaguje na dotyk.
    expect(find.text(_appScreen).hitTestable(), findsNothing);
    // Jeden rozkaz — bez licznika.
    expect(find.textContaining('Rozkaz 1 z'), findsNothing);

    expect(alerts.map((e) => e.kind), [SpecialOrderEventKind.received]);
    // Przebudowania i kolejne migawki nie powtarzają sygnału.
    await service.issue(testOrder(recipientUid: 'ktos_inny', number: '8'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(app());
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

  group('potwierdzanie', () {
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

    testWidgets('limit czasu, zapis nie doszedł: niesprzeczny komunikat i „Spróbuj ponownie"; ponowienie potwierdza',
        (tester) async {
      final id = await service.issue(testOrder());
      await pumpApp(tester);
      service.onAcknowledge = (_) async => throw TimeoutException('brak odpowiedzi');

      await tickAndConfirm(tester);
      await tester.pumpAndSettle();

      expect(find.text(_fullScreenTitle), findsOneWidget);
      expect(find.text('Rozkaz NIE jest potwierdzony'), findsOneWidget);
      expect(find.text(kSpecialOrderAckNoResponse), findsOneWidget);
      expect(find.textContaining('sprawdź listę rozkazów'), findsNothing);
      expect(find.text(_confirmLabel), findsNothing);
      // Dokument nie pokazuje „Otrzymał …, godz." — tylko „czeka na potwierdzenie".
      expect(find.text('Otrzymał: Kowalski — czeka na potwierdzenie'), findsOneWidget);
      expect(tester.widget<SpecialOrderStatusChip>(find.byType(SpecialOrderStatusChip)).status, SpecialOrderStatus.issued);
      expect((await doc(id))['status'], 'issued');

      service.onAcknowledge = null;
      await tickAndConfirm(tester, label: 'Spróbuj ponownie');
      await tester.pumpAndSettle();
      expect(find.text(_fullScreenTitle), findsNothing);
      expect((await doc(id))['status'], 'acknowledged');
    });

    testWidgets('limit czasu, ale zapis doszedł: rozkaz JEST potwierdzony — pełny ekran znika sam, bez ponawiania',
        (tester) async {
      final id = await service.issue(testOrder());
      await pumpApp(tester);
      // Serwer przyjął zapis, odpowiedź nie wróciła w limicie czasu.
      service.onAcknowledge = (real) async {
        await real();
        throw TimeoutException('brak odpowiedzi');
      };

      await tickAndConfirm(tester);
      await tester.pumpAndSettle();

      expect((await doc(id))['status'], 'acknowledged');
      expect(find.text(_fullScreenTitle), findsNothing, reason: 'lista z serwera mówi „potwierdzony"');
      expect(find.text('Rozkaz NIE jest potwierdzony'), findsNothing);
      expect(find.text('Spróbuj ponownie'), findsNothing);
      expect(find.textContaining('Niepotwierdzony rozkaz'), findsNothing);
      expect(find.text(_appScreen).hitTestable(), findsOneWidget);
      expect(provider.byId(id)!.status, SpecialOrderStatus.acknowledged);
      expect(service.acknowledgeCalls, 1);
    });

    testWidgets('rozkaz odwołany w chwili potwierdzania: bez „błędu zapisu", od razu informacja o odwołaniu',
        (tester) async {
      final id = await service.issue(testOrder());
      await pumpApp(tester);
      // Wydający odwołuje tuż przed tym, jak potwierdzenie dochodzi do serwera.
      service.onAcknowledge = (real) async {
        await revoke(id);
        await real();
      };

      await tickAndConfirm(tester);
      await tester.pumpAndSettle();

      expect((await doc(id))['status'], 'revoked');
      expect(find.text('Rozkaz S nr 7 został ODWOŁANY'), findsOneWidget);
      expect(find.text('Powód: pomyłka'), findsOneWidget);
      expect(find.text(_fullScreenTitle), findsNothing);
      expect(find.text('Rozkaz NIE jest potwierdzony'), findsNothing);
      expect(find.text('Spróbuj ponownie'), findsNothing);
      expect(alerts.map((e) => e.kind), [SpecialOrderEventKind.received, SpecialOrderEventKind.revoked]);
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
  });

  group('„Odłóż" i kolejka', () {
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

      await arm(tester);
      await tester.tap(find.text(_deferLabel));
      await tester.pumpAndSettle();
      expect(find.text(_fullScreenTitle), findsNothing);
      expect(find.text('Niepotwierdzone rozkazy: 2 (S nr 7, O nr 3) — dotknij'), findsOneWidget);

      await tester.tap(find.textContaining('Niepotwierdzone rozkazy'));
      await tester.pumpAndSettle();
      expect(find.text('S nr 7 · pociąg 5/23'), findsOneWidget);
      expect(find.text('Rozkaz 1 z 2'), findsOneWidget);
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
  });

  group('odwołanie', () {
    testWidgets('potwierdzonego rozkazu: jednorazowa informacja z godziną, osobą i powodem', (tester) async {
      final id = await service.issue(testOrder());
      await pumpApp(tester);
      await tickAndConfirm(tester);
      await tester.pumpAndSettle();
      alerts.clear();

      await revoke(id);
      await tester.pumpAndSettle();
      await arm(tester);

      expect(find.text(_revokedTitle), findsOneWidget);
      expect(find.text('Rozkaz S nr 7 został ODWOŁANY'), findsOneWidget);
      expect(find.text('Godz. 15:00'), findsOneWidget);
      expect(find.text('Odwołał: Nowak'), findsOneWidget);
      expect(find.text('Powód: pomyłka'), findsOneWidget);
      expect(tester.widget<SpecialOrderDocument>(find.byType(SpecialOrderDocument)).order.status,
          SpecialOrderStatus.revoked);
      expect(find.text(_appScreen).hitTestable(), findsNothing);
      expect(tester.getSize(_filledButton(_understood)).height, greaterThanOrEqualTo(64));
      expect(alerts.map((e) => e.kind), [SpecialOrderEventKind.revoked]);

      await tester.tap(_filledButton(_understood));
      await tester.pumpAndSettle();
      expect(find.text(_revokedTitle), findsNothing);
      expect(find.text(_appScreen).hitTestable(), findsOneWidget);

      // Kolejne migawki nie przywracają informacji ani sygnału.
      await service.issue(testOrder(recipientUid: 'ktos_inny', number: '9'));
      await tester.pumpAndSettle();
      expect(find.text(_revokedTitle), findsNothing);
      expect(alerts, hasLength(1));
    });

    testWidgets('rozkazu stojącego na pełnym ekranie: zastępuje go informacja o odwołaniu', (tester) async {
      final id = await service.issue(testOrder());
      await pumpApp(tester);
      expect(find.text(_fullScreenTitle), findsOneWidget);

      await revoke(id);
      await tester.pumpAndSettle();
      await arm(tester);

      expect(find.text(_fullScreenTitle), findsNothing);
      expect(find.text(_confirmLabel), findsNothing, reason: 'odwołanego rozkazu nie da się potwierdzić');
      expect(find.text('Rozkaz S nr 7 został ODWOŁANY'), findsOneWidget);

      await tester.tap(_filledButton(_understood));
      await tester.pumpAndSettle();
      expect(find.text(_appScreen).hitTestable(), findsOneWidget);
      expect(find.textContaining('Niepotwierdzony rozkaz'), findsNothing);
    });

    testWidgets('ma pierwszeństwo przed czekającym rozkazem; potem wraca czekający', (tester) async {
      final old = await service.issue(testOrder(number: '5', issuedAt: DateTime(2026, 11, 29, 13, 0)));
      await service.acknowledge(old, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 13, 2));
      await pumpApp(tester);

      await service.issue(testOrder(number: '7'));
      await revoke(old);
      await tester.pumpAndSettle();
      await arm(tester);

      expect(find.text('Rozkaz S nr 5 został ODWOŁANY'), findsOneWidget);
      expect(find.text(_fullScreenTitle), findsNothing);

      await tester.tap(_filledButton(_understood));
      await tester.pumpAndSettle();
      expect(find.text(_fullScreenTitle), findsOneWidget);
      expect(find.text('S nr 7 · pociąg 5/23'), findsOneWidget);
    });
  });

  // Pełny ekran wyskakuje bez uprzedzenia — często pod kciuk, który właśnie
  // coś naciskał — i podmienia się w jednej klatce. Przez sekundę po
  // pojawieniu się albo podmianie strony „Rozumiem" i „Odłóż" nie działają.
  group('przypadkowe dotknięcie', () {
    testWidgets('dotknięcie w pierwszej klatce po pojawieniu się odwołania nie zamyka go; po sekundzie „Rozumiem" działa',
        (tester) async {
      final id = await service.issue(testOrder());
      await service.acknowledge(id, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 14, 6));
      await pumpApp(tester);
      expect(find.text(_appScreen).hitTestable(), findsOneWidget);

      await revoke(id);
      await pumpUntilFound(tester, find.text(_revokedTitle));

      // Stan widać: inny napis i ikona, przycisk nieaktywny.
      expect(find.text(_understood), findsNothing);
      expect(_enabled(tester, _understoodNotYet), isFalse);
      expect(find.byIcon(Icons.hourglass_top), findsOneWidget);
      final spot = tester.getCenter(_filledButton(_understoodNotYet));

      await tester.tapAt(spot);
      await tester.pump();
      expect(find.text(_revokedTitle), findsOneWidget);
      expect(provider.revocationNotices, hasLength(1));

      // Tuż przed końcem zwłoki — dalej nic.
      await tester.pump(const Duration(milliseconds: 700));
      await tester.tapAt(spot);
      await tester.pump();
      expect(find.text(_revokedTitle), findsOneWidget);

      await arm(tester);
      expect(_enabled(tester, _understood), isTrue);
      expect(find.byIcon(Icons.hourglass_top), findsNothing);
      await tester.tapAt(spot);
      await tester.pumpAndSettle();
      expect(find.text(_revokedTitle), findsNothing);
      expect(provider.revocationNotices, isEmpty);
    });

    testWidgets('dwa odwołania i dwa szybkie dotknięcia: drugie odwołanie zostaje na ekranie', (tester) async {
      final a = await service.issue(testOrder(number: '7', issuedAt: DateTime(2026, 11, 29, 14, 5)));
      final b = await service.issue(testOrder(number: '8', issuedAt: DateTime(2026, 11, 29, 14, 6)));
      await service.acknowledge(a, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 14, 6));
      await service.acknowledge(b, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 14, 7));
      await pumpApp(tester);

      await revoke(a);
      await revoke(b);
      await tester.pumpAndSettle();
      await arm(tester);
      final notices = provider.revocationNotices;
      expect(notices, hasLength(2));
      expect(find.text('Rozkaz S nr ${notices.first.number} został ODWOŁANY'), findsOneWidget);
      expect(find.text('Odwołane: 2'), findsOneWidget);

      final spot = tester.getCenter(_filledButton(_understood));
      await tester.tapAt(spot);
      await tester.pump();
      await tester.tapAt(spot);
      await tester.pump();

      expect(provider.revocationNotices.map((o) => o.id), [notices.last.id], reason: 'zamknięte tylko pierwsze');
      expect(find.text('Rozkaz S nr ${notices.last.number} został ODWOŁANY'), findsOneWidget);
      expect(_enabled(tester, _understoodNotYet), isFalse);

      await arm(tester);
      await tester.tapAt(spot);
      await tester.pumpAndSettle();
      expect(find.text(_revokedTitle), findsNothing);
    });

    testWidgets('odwołanie wchodzące na czekający rozkaz nie zamyka się dotknięciem w miejscu „Odłóż"',
        (tester) async {
      final id = await service.issue(testOrder());
      await pumpApp(tester);
      final deferRect = tester.getRect(_outlinedButton(_deferLabel));

      await revoke(id);
      await pumpUntilFound(tester, find.text(_revokedTitle));

      // Kciuk szedł do „Odłóż" — strona podmieniła się pod nim.
      await tester.tapAt(deferRect.center);
      await tester.pump();
      expect(find.text(_revokedTitle), findsOneWidget);
      expect(provider.revocationNotices, hasLength(1));

      // Także po zwłoce: „Rozumiem" leży w innym miejscu niż „Odłóż".
      await arm(tester);
      final understoodRect = tester.getRect(_filledButton(_understood));
      expect(understoodRect.overlaps(deferRect), isFalse);
      await tester.tapAt(deferRect.center);
      await tester.pump();
      expect(find.text(_revokedTitle), findsOneWidget);

      await tester.tap(_filledButton(_understood));
      await tester.pumpAndSettle();
      expect(find.text(_revokedTitle), findsNothing);
    });

    testWidgets('dwa rozkazy i podwójne „Odłóż": odłożony zostaje tylko pierwszy', (tester) async {
      await service.issue(testOrder(number: '7', issuedAt: DateTime(2026, 11, 29, 14, 5)));
      await service.issue(testOrder(kind: SpecialOrderKind.o, number: '3', issuedAt: DateTime(2026, 11, 29, 14, 6)));
      await pumpApp(tester);

      final spot = tester.getCenter(_outlinedButton(_deferLabel));
      await tester.tapAt(spot);
      await tester.pump();
      await tester.tapAt(spot);
      await tester.pump();

      expect(find.text(_fullScreenTitle), findsOneWidget);
      expect(find.text('O nr 3 · pociąg 5/23'), findsOneWidget, reason: 'drugi rozkaz dalej stoi na pełnym ekranie');
      expect(find.text('Niepotwierdzony rozkaz S nr 7 — dotknij'), findsOneWidget);
      // Stan widać na przycisku.
      expect(find.text(_deferLabel), findsNothing);
      expect(tester.widget<OutlinedButton>(_outlinedButton(_deferNotYet)).onPressed, isNull);

      await arm(tester);
      await tester.tapAt(spot);
      await tester.pumpAndSettle();
      expect(find.text(_fullScreenTitle), findsNothing);
      expect(find.text('Niepotwierdzone rozkazy: 2 (S nr 7, O nr 3) — dotknij'), findsOneWidget);
    });

    testWidgets('rozkaz, który wszedł na pełny ekran w trakcie pracy, też zaczyna z nieaktywnym „Odłóż"',
        (tester) async {
      await pumpApp(tester);
      await service.issue(testOrder());
      await pumpUntilFound(tester, find.text(_fullScreenTitle));

      final spot = tester.getCenter(_outlinedButton(_deferNotYet));
      await tester.tapAt(spot);
      await tester.pump();
      expect(find.text(_fullScreenTitle), findsOneWidget);
      expect(find.textContaining('Niepotwierdzony rozkaz'), findsNothing);

      await arm(tester);
      await tester.tapAt(spot);
      await tester.pumpAndSettle();
      expect(find.text(_fullScreenTitle), findsNothing);
    });

    testWidgets('zwłoka jest wstrzykiwana: zero wyłącza ją całkiem', (tester) async {
      await service.issue(testOrder());
      await pumpApp(tester, armed: false, armDelay: Duration.zero);

      expect(find.text(_deferLabel), findsOneWidget);
      await tester.tap(find.text(_deferLabel));
      await tester.pump();
      expect(find.text(_fullScreenTitle), findsNothing);
    });
  });

  group('rozkazy zaległe', () {
    // Zegar: 29.11 14:07; rozkaz z 27.11 22:00 czeka dłużej niż 12 h.
    SpecialOrder staleOrder() => testOrder(orderDate: '2026-11-27', issuedAt: DateTime(2026, 11, 27, 22, 0));
    const staleBar = 'Zaległy niepotwierdzony rozkaz S nr 7 z 27.11 — dotknij';

    testWidgets('nie staje sam na pełnym ekranie i nie daje sygnału — ma stały pasek', (tester) async {
      await service.issue(staleOrder());
      await pumpApp(tester);

      expect(find.text(_fullScreenTitle), findsNothing);
      expect(find.text(_staleTitle), findsNothing);
      expect(find.text(_appScreen).hitTestable(), findsOneWidget);
      expect(alerts, isEmpty);
      expect(find.text(staleBar), findsOneWidget);
      final bar = find.byKey(const ValueKey('special-orders-stale-bar'));
      expect(tester.getSize(bar).height, greaterThanOrEqualTo(48));
      // Stan ikoną i słowem, nie samym kolorem.
      expect(find.descendant(of: bar, matching: find.byIcon(Icons.history)), findsOneWidget);
    });

    testWidgets('dotknięcie paska otwiera rozkaz z datą wydania; „Zamknij" wraca do paska; potwierdzenie działa',
        (tester) async {
      final id = await service.issue(staleOrder());
      await pumpApp(tester);

      await tester.tap(find.text(staleBar));
      await tester.pumpAndSettle();
      expect(find.text(_staleTitle), findsOneWidget);
      expect(find.text(_fullScreenTitle), findsNothing, reason: 'to nie jest świeżo podyktowany rozkaz');
      expect(find.text('Wydany 27.11.2026, godz. 22:00'), findsOneWidget);
      expect(find.textContaining('ROZKAZ ZALEGŁY — niepotwierdzony od ponad 12 godzin'), findsOneWidget);
      expect(find.text('Wydany 27.11.2026, godz. 22:00. Zgłoś dyspozytorowi.'), findsOneWidget);
      expect(find.text(staleBar), findsNothing);
      expect(alerts, isEmpty);

      await arm(tester);
      await tester.tap(find.text('Zamknij'));
      await tester.pumpAndSettle();
      expect(find.text(_staleTitle), findsNothing);
      expect(find.text(staleBar), findsOneWidget);
      expect(find.textContaining('Niepotwierdzony rozkaz'), findsNothing, reason: 'zaległy ma własny pasek');

      await tester.tap(find.text(staleBar));
      await tester.pumpAndSettle();
      await tickAndConfirm(tester);
      await tester.pumpAndSettle();
      expect((await doc(id))['status'], 'acknowledged');
      expect(find.text(_staleTitle), findsNothing);
      expect(find.text(staleBar), findsNothing);
    });

    testWidgets('świeży rozkaz staje na pełnym ekranie mimo zaległego; zaległy zostaje na pasku', (tester) async {
      await service.issue(staleOrder());
      await service.issue(testOrder(kind: SpecialOrderKind.o, number: '3', issuedAt: DateTime(2026, 11, 29, 14, 6)));
      await pumpApp(tester);

      expect(find.text(_fullScreenTitle), findsOneWidget);
      expect(find.text('O nr 3 · pociąg 5/23'), findsOneWidget);
      expect(find.textContaining('Rozkaz 1 z'), findsNothing, reason: 'zaległy nie stoi w kolejce pełnego ekranu');
      expect(alerts.map((e) => e.order.number), ['3']);

      await tester.tap(find.text(_deferLabel));
      await tester.pumpAndSettle();
      expect(find.text(staleBar), findsOneWidget);
      expect(find.text('Niepotwierdzony rozkaz O nr 3 — dotknij'), findsOneWidget);
    });

    testWidgets('każda strona pełnoekranowa pokazuje datę i godzinę wydania', (tester) async {
      final id = await service.issue(testOrder());
      await pumpApp(tester);
      expect(find.text('Wydany 29.11.2026, godz. 14:05'), findsOneWidget);

      await revoke(id);
      await tester.pumpAndSettle();
      expect(find.text(_revokedTitle), findsOneWidget);
      expect(find.text('Wydany 29.11.2026, godz. 14:05'), findsOneWidget);
    });
  });

  group('sygnał', () {
    testWidgets('po „Odłóż" sygnał wraca co 2 minuty — bez zasłaniania ekranu — aż do potwierdzenia', (tester) async {
      final id = await service.issue(testOrder());
      await pumpApp(tester);
      await tester.tap(find.text(_deferLabel));
      await tester.pumpAndSettle();
      alerts.clear();

      await tester.pump(const Duration(minutes: 1, seconds: 50));
      expect(alerts, isEmpty);
      await tester.pump(const Duration(seconds: 10));
      expect(alerts.map((e) => (e.kind, e.order.id)), [(SpecialOrderEventKind.reminder, id)]);
      expect(find.text(_fullScreenTitle), findsNothing, reason: 'maszynista odłożył, bo prowadzi');
      expect(find.text(_appScreen).hitTestable(), findsOneWidget);

      await tester.pump(kSpecialOrderReminderInterval);
      expect(alerts, hasLength(2));

      // Rozkaz wrócił na pełny ekran — przypominać nie trzeba.
      await tester.tap(find.text('Niepotwierdzony rozkaz S nr 7 — dotknij'));
      await tester.pumpAndSettle();
      alerts.clear();
      await tester.pump(const Duration(minutes: 5));
      expect(alerts, isEmpty);

      await arm(tester);
      await tester.tap(find.text(_deferLabel));
      await tester.pumpAndSettle();
      await tester.pump(kSpecialOrderReminderInterval);
      expect(alerts, hasLength(1));

      await tester.tap(find.text('Niepotwierdzony rozkaz S nr 7 — dotknij'));
      await tester.pumpAndSettle();
      await tickAndConfirm(tester);
      await tester.pumpAndSettle();
      alerts.clear();
      await tester.pump(const Duration(minutes: 10));
      expect(alerts, isEmpty, reason: 'potwierdzony rozkaz nie przypomina');
    });

    testWidgets('odstęp jest wstrzykiwany; przy kilku odłożonych jeden sygnał naraz — o najstarszym', (tester) async {
      await service.issue(testOrder(number: '7', issuedAt: DateTime(2026, 11, 29, 14, 5)));
      await service.issue(testOrder(kind: SpecialOrderKind.o, number: '3', issuedAt: DateTime(2026, 11, 29, 14, 6)));
      await pumpApp(tester, reminderInterval: const Duration(seconds: 30));
      await tester.tap(find.text(_deferLabel));
      await tester.pumpAndSettle();
      await arm(tester);
      await tester.tap(find.text(_deferLabel));
      await tester.pumpAndSettle();
      alerts.clear();

      await tester.pump(const Duration(seconds: 30));
      expect(alerts.map((e) => (e.kind, e.order.number)), [(SpecialOrderEventKind.reminder, '7')]);
    });

    testWidgets('odwołanie odłożonego rozkazu kończy przypominanie', (tester) async {
      final id = await service.issue(testOrder());
      await pumpApp(tester);
      await tester.tap(find.text(_deferLabel));
      await tester.pumpAndSettle();

      await revoke(id);
      await tester.pumpAndSettle();
      alerts.clear();
      await tester.pump(const Duration(minutes: 10));
      expect(alerts, isEmpty);
    });

    testWidgets('odłożony rozkaz, który przeleżał 12 h, przestaje przypominać i przechodzi na pasek zaległych',
        (tester) async {
      await service.issue(testOrder());
      await pumpApp(tester);
      await tester.tap(find.text(_deferLabel));
      await tester.pumpAndSettle();
      alerts.clear();

      clock = DateTime(2026, 11, 30, 2, 6);
      await tester.pump(kSpecialOrderReminderInterval);
      await tester.pump();

      expect(alerts, isEmpty);
      expect(find.textContaining('Niepotwierdzony rozkaz'), findsNothing);
      expect(find.text('Zaległy niepotwierdzony rozkaz S nr 7 z 29.11 — dotknij'), findsOneWidget);
      await tester.pump(const Duration(minutes: 10));
      expect(alerts, isEmpty);
    });

    testWidgets('domyślny sygnał: wibracja i powiadomienie — bez dźwięku systemowego, którego platformy nie grają',
        (tester) async {
      final calls = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        calls.add(call.method);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));

      defaultSpecialOrderAlert(SpecialOrderEvent(SpecialOrderEventKind.received, testOrder()));
      await tester.pump();

      expect(calls, contains('HapticFeedback.vibrate'));
      expect(calls, isNot(contains('SystemSound.play')));
      // Brak wtyczki powiadomień (jak tutaj) niczego nie wywraca.
      expect(tester.takeException(), isNull);
    });
  });

  group('brak połączenia i zerwany nasłuch', () {
    testWidgets('zerwany nasłuch rozkazów widać na górze każdego ekranu; dotknięcie ponawia', (tester) async {
      var fail = true;
      service.onWatch = (uid) => fail
          ? Stream.error(FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'))
          : SpecialOrderSyncService(firestore: firestore).watchSnapshotsForRecipient(uid);
      await service.issue(testOrder());
      await pumpApp(tester);

      final bar = find.text(_streamErrorBar);
      expect(bar, findsOneWidget);
      expect(find.text(_offlineBar), findsNothing, reason: 'jeden komunikat o łączności naraz');
      expect(find.text(_fullScreenTitle), findsNothing);

      fail = false;
      await tester.tap(bar);
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
      expect(find.text(_fullScreenTitle), findsOneWidget);
    });

    testWidgets('lista z pamięci urządzenia dłużej niż 20 s: nieblokujący pasek, który znika po odpowiedzi serwera',
        (tester) async {
      final stream = scriptStream();
      await pumpApp(tester);
      stream.add(cacheSnapshot(const []));
      await tester.pump();
      expect(find.text(_offlineBar), findsNothing, reason: 'przy starcie lista bywa z pamięci przez chwilę');

      await tester.pump(const Duration(seconds: 20));
      await tester.pump();
      expect(find.text(_offlineBar), findsOneWidget);
      final bar = find.byKey(const ValueKey('special-orders-offline-bar'));
      expect(find.descendant(of: bar, matching: find.byIcon(Icons.wifi_off)), findsOneWidget);
      expect(tester.getSize(bar).height, greaterThanOrEqualTo(48));
      // Nie blokuje: aplikacja pod paskiem działa, pasek nie udaje przycisku.
      expect(find.text(_appScreen).hitTestable(), findsOneWidget);
      expect(find.descendant(of: bar, matching: find.byIcon(Icons.chevron_right)), findsNothing);
      expect(tester.getTopLeft(find.text(_offlineBar)).dy, lessThan(tester.getTopLeft(find.text(_appScreen)).dy));

      stream.add(serverSnapshot(const []));
      await tester.pumpAndSettle();
      expect(find.text(_offlineBar), findsNothing);
    });

    testWidgets('konto, które rozkazów nie dostaje, nie ogląda pasków łączności — dopóki nie ma żadnego rozkazu',
        (tester) async {
      final stream = scriptStream();
      provider.bind('dysp7', 'Anna Dyspozytor', expectsOrders: false);
      await pumpApp(tester, bind: false);
      stream.add(cacheSnapshot(const []));
      await tester.pump(const Duration(seconds: 20));
      await tester.pump();

      expect(provider.offline, isTrue);
      expect(find.text(_offlineBar), findsNothing);

      // Rozkaz adresowany do takiego konta pokazuje się normalnie — a z nim
      // ostrzeżenie, bo teraz łączność ma dla tej osoby znaczenie.
      stream.add(cacheSnapshot([storedOrder('a', testOrder(recipientUid: 'dysp7'))]));
      await tester.pumpAndSettle();
      expect(find.text(_fullScreenTitle), findsOneWidget);
      expect(find.text(_offlineBar), findsOneWidget);
      expect(alerts.map((e) => e.kind), [SpecialOrderEventKind.received]);

      provider.unbind();
      await tester.pump();
    });

    testWidgets('zerwany nasłuch u konta, które rozkazów nie dostaje: bez paska; u maszynisty — pasek', (tester) async {
      service.onWatch = (_) => Stream.error(FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'));
      provider.bind('dysp7', 'Anna Dyspozytor', expectsOrders: false);
      await pumpApp(tester, bind: false);
      expect(provider.streamError, isNotNull);
      expect(find.text(_streamErrorBar), findsNothing);

      // To samo konto dostaje uprawnienie jazdy.
      provider.bind('dysp7', 'Anna Dyspozytor', expectsOrders: true);
      await tester.pumpAndSettle();
      expect(find.text(_streamErrorBar), findsOneWidget);

      provider.unbind();
      await tester.pump();
    });
  });

  group('przykrycie aplikacji (covering)', () {
    testWidgets('notifier podąża za pełnym ekranem i nie powiadamia w trakcie budowania', (tester) async {
      final covering = ValueNotifier<bool>(false);
      addTearDown(covering.dispose);
      final changes = <bool>[];
      covering.addListener(() => changes.add(covering.value));

      tester.view.physicalSize = const Size(600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      provider.bind('masz1', 'Jan Kowalski');
      // Słuchacz NAD bramką, jak w main.dart: gdyby bramka zmieniała
      // notifier w trakcie budowania, przebudowanie przodka rzuciłoby błąd.
      await tester.pumpWidget(
        ValueListenableBuilder<bool>(
          valueListenable: covering,
          builder: (context, covered, child) => KeyedSubtree(child: child!),
          child: app(covering: covering),
        ),
      );
      await tester.pumpAndSettle();
      expect(covering.value, isFalse);
      expect(changes, isEmpty);

      // Rozkaz staje na pełnym ekranie.
      final id = await service.issue(testOrder());
      await tester.pumpAndSettle();
      expect(find.text(_fullScreenTitle), findsOneWidget);
      expect(covering.value, isTrue);

      // „Odłóż" — zostaje pasek, aplikacja odkryta.
      await arm(tester);
      await tester.tap(find.text(_deferLabel));
      await tester.pumpAndSettle();
      expect(covering.value, isFalse);

      // Powrót z paska i potwierdzenie.
      await tester.tap(find.text('Niepotwierdzony rozkaz S nr 7 — dotknij'));
      await tester.pumpAndSettle();
      expect(covering.value, isTrue);
      await tickAndConfirm(tester);
      await tester.pumpAndSettle();
      expect(covering.value, isFalse);

      // Odwołanie i „Rozumiem".
      await revoke(id);
      await tester.pumpAndSettle();
      expect(find.text(_revokedTitle), findsOneWidget);
      expect(covering.value, isTrue);
      await arm(tester);
      await tester.tap(_filledButton(_understood));
      await tester.pumpAndSettle();
      expect(covering.value, isFalse);

      expect(changes, [true, false, true, false, true, false]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('zaległy rozkaz otwarty z paska też przykrywa; sam pasek — nie', (tester) async {
      final covering = ValueNotifier<bool>(false);
      addTearDown(covering.dispose);
      await service.issue(testOrder(orderDate: '2026-11-27', issuedAt: DateTime(2026, 11, 27, 22, 0)));
      await pumpApp(tester, covering: covering);
      expect(covering.value, isFalse);

      await tester.tap(find.textContaining('Zaległy niepotwierdzony rozkaz'));
      await tester.pumpAndSettle();
      expect(covering.value, isTrue);
    });

    testWidgets('usunięcie bramki z drzewa zwalnia „wstecz"', (tester) async {
      final covering = ValueNotifier<bool>(false);
      addTearDown(covering.dispose);
      await service.issue(testOrder());
      await pumpApp(tester, covering: covering);
      expect(covering.value, isTrue);

      await tester.pumpWidget(const SizedBox());
      expect(covering.value, isFalse);
    });

    testWidgets('bramka zdjęta, gdy słuchacz nad nią zostaje: „wstecz" zwolnione bez błędu w trakcie budowania',
        (tester) async {
      final covering = ValueNotifier<bool>(false);
      addTearDown(covering.dispose);
      final showGate = ValueNotifier<bool>(true);
      addTearDown(showGate.dispose);
      tester.view.physicalSize = const Size(600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await service.issue(testOrder());
      provider.bind('masz1', 'Jan Kowalski');

      // Słuchacz przykrycia (jak w main.dart) zostaje w drzewie, znika tylko
      // bramka. Gdyby dispose zmieniał notifier od razu, przebudowanie
      // słuchacza przy zablokowanym drzewie rzuciłoby błąd.
      await tester.pumpWidget(
        ValueListenableBuilder<bool>(
          valueListenable: covering,
          builder: (context, covered, child) => KeyedSubtree(child: child!),
          child: ValueListenableBuilder<bool>(
            valueListenable: showGate,
            builder: (context, show, _) => show ? app(covering: covering) : const SizedBox(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(covering.value, isTrue);

      showGate.value = false;
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(covering.value, isFalse);
    });

    testWidgets('notifier zwolniony razem z właścicielem w tej samej klatce: bez błędu', (tester) async {
      tester.view.physicalSize = const Size(600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await service.issue(testOrder());
      provider.bind('masz1', 'Jan Kowalski');
      await tester.pumpWidget(_CoveringOwner(builder: (covering) => app(covering: covering)));
      await tester.pumpAndSettle();
      expect(tester.state<_CoveringOwnerState>(find.byType(_CoveringOwner)).covering.value, isTrue);

      // Zamknięcie aplikacji: bramka i właściciel notifiera znikają razem.
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });

    testWidgets('wylogowanie zdejmuje pełny ekran i przykrycie', (tester) async {
      final covering = ValueNotifier<bool>(false);
      addTearDown(covering.dispose);
      await service.issue(testOrder());
      await pumpApp(tester, covering: covering);
      expect(find.text(_fullScreenTitle), findsOneWidget);

      provider.unbind();
      await tester.pumpAndSettle();
      expect(find.text(_fullScreenTitle), findsNothing);
      expect(find.text(_appScreen).hitTestable(), findsOneWidget);
      expect(covering.value, isFalse);
    });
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

    test('przypomnienie o odłożonym rozkazie mówi, że nadal jest niepotwierdzony', () {
      final text = specialOrderAlertText(SpecialOrderEvent(SpecialOrderEventKind.reminder, testOrder()));
      expect(text.title, 'Rozkaz S nr 7 — nadal niepotwierdzony');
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

/// Właściciel notifiera przykrycia — jak State w main.dart: tworzy go i
/// zwalnia w dispose, w tej samej klatce, w której znika bramka.
class _CoveringOwner extends StatefulWidget {
  final Widget Function(ValueNotifier<bool> covering) builder;

  const _CoveringOwner({required this.builder});

  @override
  State<_CoveringOwner> createState() => _CoveringOwnerState();
}

class _CoveringOwnerState extends State<_CoveringOwner> {
  final covering = ValueNotifier<bool>(false);

  @override
  void dispose() {
    covering.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(covering);
}
