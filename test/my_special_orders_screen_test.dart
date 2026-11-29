import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/special_order.dart';
import 'package:maszynista_metra/models/special_order_template.dart';
import 'package:maszynista_metra/providers/special_order_provider.dart';
import 'package:maszynista_metra/screens/my_special_orders_screen.dart';
import 'package:maszynista_metra/screens/special_order_acknowledge_screen.dart';
import 'package:maszynista_metra/services/special_order_sync_service.dart';
import 'package:maszynista_metra/widgets/special_order_document.dart';

import 'special_order_fixtures.dart';

const _confirmLabel = 'Potwierdzam treść i odbiór rozkazu';
const _matchesRadio = 'Treść zgodna z podyktowaną przez radio';

Finder _filledButton(String label) =>
    find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w is FilledButton));

double _top(WidgetTester tester, Finder finder) => tester.getTopLeft(finder).dy;

void main() {
  late FakeFirebaseFirestore firestore;
  late ScriptedSpecialOrderService service;
  late SpecialOrderProvider provider;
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
  });

  tearDown(() => provider.dispose());

  /// Ekran listy dla konta `masz1`. Szeroki i wysoki widok: czcionka testowa
  /// ma znaki szerokości równej wysokości, więc na 400 px nie mieści się to,
  /// co na telefonie mieści się swobodnie; wysokość — żeby lista zbudowała
  /// wszystkie wiersze naraz.
  Future<void> pumpList(WidgetTester tester, {bool settle = true}) async {
    tester.view.physicalSize = const Size(600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    provider.bind('masz1', 'Jan Kowalski');
    await tester.pumpWidget(MaterialApp(home: MySpecialOrdersScreen(provider: provider, now: () => clock)));
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  /// Dwa czekające, dziś jeden odwołany i jeden potwierdzony, wczoraj jeden
  /// potwierdzony. Zwraca id po numerach rozkazów.
  Future<Map<String, String>> seedHistory() async {
    final ids = <String, String>{};
    ids['8'] = await service.issue(
      testOrder(kind: SpecialOrderKind.o, number: '8', issuedAt: DateTime(2026, 11, 29, 14, 6)),
    );
    ids['7'] = await service.issue(testOrder(number: '7', issuedAt: DateTime(2026, 11, 29, 14, 5)));
    ids['6'] = await service.issue(testOrder(number: '6', issuedAt: DateTime(2026, 11, 29, 10, 0)));
    await service.revoke(ids['6']!,
        byUid: 'dysp1', byName: 'Nowak', at: DateTime(2026, 11, 29, 10, 30), reason: 'pomyłka');
    ids['5'] = await service.issue(testOrder(number: '5', issuedAt: DateTime(2026, 11, 29, 9, 0)));
    await service.acknowledge(ids['5']!, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 9, 2));
    ids['2'] = await service.issue(
      testOrder(number: '2', orderDate: '2026-11-28', issuedAt: DateTime(2026, 11, 28, 22, 0)),
    );
    await service.acknowledge(ids['2']!, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 28, 22, 1));
    return ids;
  }

  group('stany listy', () {
    testWidgets('ładowanie, dopóki nie przyszła pierwsza migawka', (tester) async {
      final never = StreamController<List<SpecialOrder>>();
      addTearDown(never.close);
      service.onWatch = (_) => never.stream;
      await pumpList(tester, settle: false);

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('Wczytuję rozkazy…'), findsOneWidget);
      expect(find.text('Nie masz rozkazów szczególnych'), findsNothing, reason: '„pusto" dopiero, gdy to wiadomo');
    });

    testWidgets('pusto', (tester) async {
      await service.issue(testOrder(recipientUid: 'ktos_inny'));
      await pumpList(tester);
      expect(find.text('Nie masz rozkazów szczególnych'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('błąd z ponowieniem — nie „pusto"', (tester) async {
      await service.issue(testOrder());
      var fail = true;
      service.onWatch = (uid) => fail
          ? Stream.error(FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'))
          : SpecialOrderSyncService(firestore: firestore).watchForRecipient(uid);
      await pumpList(tester);

      expect(find.text('Nie udało się połączyć z listą rozkazów szczególnych.'), findsOneWidget);
      expect(find.text('Nie masz rozkazów szczególnych'), findsNothing);

      fail = false;
      await tester.tap(_filledButton('Spróbuj ponownie'));
      await tester.pumpAndSettle();
      expect(find.text('Rozkaz S nr 7'), findsOneWidget);
      expect(find.text('Nie udało się połączyć z listą rozkazów szczególnych.'), findsNothing);
    });

    testWidgets('zerwany nasłuch przy wczytanej liście: lista zostaje, z ostrzeżeniem, że może być nieaktualna',
        (tester) async {
      final stream = StreamController<List<SpecialOrder>>();
      addTearDown(stream.close);
      service.onWatch = (_) => stream.stream;
      await pumpList(tester, settle: false);

      stream.add([SpecialOrder.fromFirestore('a', testOrder().toFirestore())]);
      await tester.pumpAndSettle();
      expect(find.text('Rozkaz S nr 7'), findsOneWidget);

      stream.addError(FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'));
      await tester.pumpAndSettle();
      expect(find.text('Rozkaz S nr 7'), findsOneWidget);
      expect(
        find.text('Nie udało się połączyć z listą rozkazów szczególnych. Lista może być nieaktualna.'),
        findsOneWidget,
      );
      expect(find.text('Ponów'), findsOneWidget);

      // Kończy licznik samoczynnego ponowienia przed końcem testu.
      provider.unbind();
      await tester.pump();
    });
  });

  group('kolejność i wiersze', () {
    testWidgets('czekające na górze w kolejności wydania, niżej historia dniami — dzisiejsza rozwinięta',
        (tester) async {
      await seedHistory();
      await pumpList(tester);

      final waitingHeader = find.text('Czekają na potwierdzenie (2)');
      final historyHeader = find.text('Historia');
      final today = find.text('Dzisiaj · 29.11.2026');
      final yesterday = find.text('28.11.2026');
      expect(waitingHeader, findsOneWidget);

      // Czekające: najstarszy pierwszy (tak były dyktowane).
      expect(_top(tester, waitingHeader), lessThan(_top(tester, find.text('Rozkaz S nr 7'))));
      expect(_top(tester, find.text('Rozkaz S nr 7')), lessThan(_top(tester, find.text('Rozkaz O nr 8'))));
      expect(_top(tester, find.text('Rozkaz O nr 8')), lessThan(_top(tester, historyHeader)));

      // Historia: dziś nad wczoraj; w dniu najnowszy pierwszy.
      expect(_top(tester, historyHeader), lessThan(_top(tester, today)));
      expect(_top(tester, today), lessThan(_top(tester, find.text('Rozkaz S nr 6'))));
      expect(_top(tester, find.text('Rozkaz S nr 6')), lessThan(_top(tester, find.text('Rozkaz S nr 5'))));
      expect(_top(tester, find.text('Rozkaz S nr 5')), lessThan(_top(tester, yesterday)));
      expect(find.text('Rozkazów: 2'), findsOneWidget);
      expect(find.text('Rozkazów: 1'), findsOneWidget);

      // Wczorajszy dzień jest zwinięty, dopóki się go nie dotknie.
      expect(find.text('Rozkaz S nr 2'), findsNothing);
      await tester.tap(yesterday);
      await tester.pumpAndSettle();
      expect(find.text('Rozkaz S nr 2'), findsOneWidget);
    });

    testWidgets('wiersz: rodzaj i numer, pociąg, kto i kiedy wydał, stan słowem', (tester) async {
      await seedHistory();
      await pumpList(tester);

      expect(find.text('Pociąg 5/23'), findsNWidgets(4));
      expect(find.text('Wydał: Nowak, godz. 14:05'), findsOneWidget);
      expect(find.text('Wydał: Nowak, godz. 10:00'), findsOneWidget);

      SpecialOrderStatus statusOf(String title) => tester
          .widget<SpecialOrderStatusChip>(find.descendant(
            of: find.ancestor(of: find.text(title), matching: find.byType(Card)).first,
            matching: find.byType(SpecialOrderStatusChip),
          ))
          .status;
      expect(statusOf('Rozkaz S nr 7'), SpecialOrderStatus.issued);
      expect(statusOf('Rozkaz S nr 6'), SpecialOrderStatus.revoked);
      expect(statusOf('Rozkaz S nr 5'), SpecialOrderStatus.acknowledged);
      // Stan zawsze także słowem, nie samym kolorem.
      expect(find.text('Czeka na potwierdzenie'), findsNWidgets(2));
      expect(find.text('Odwołany'), findsOneWidget);
      expect(find.text('Potwierdzony'), findsOneWidget);

      // Odwołany jest przekreślony już na liście; pozostałe nie.
      expect(tester.widget<Text>(find.text('Rozkaz S nr 6')).style!.decoration, TextDecoration.lineThrough);
      expect(tester.widget<Text>(find.text('Rozkaz S nr 5')).style!.decoration, isNull);
    });

    testWidgets('potwierdzony w trakcie rozkaz przechodzi z czekających do historii', (tester) async {
      final id = await service.issue(testOrder());
      await pumpList(tester);
      expect(find.text('Czekają na potwierdzenie (1)'), findsOneWidget);
      expect(find.text('Historia'), findsNothing);

      await service.acknowledge(id, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 14, 9));
      await tester.pumpAndSettle();

      expect(find.textContaining('Czekają na potwierdzenie'), findsNothing);
      expect(find.text('Historia'), findsOneWidget);
      expect(find.text('Rozkaz S nr 7'), findsOneWidget);
    });

    test('historia: bez czekających, dni malejąco, w dniu najnowszy pierwszy', () {
      SpecialOrder at(String number, String day, DateTime issuedAt, {String status = 'acknowledged'}) =>
          SpecialOrder.fromFirestore(number, {
            ...testOrder(number: number, orderDate: day, issuedAt: issuedAt).toFirestore(),
            'status': status,
          });
      final groups = groupSpecialOrderHistory([
        at('1', '2026-11-28', DateTime(2026, 11, 28, 8, 0)),
        at('2', '2026-11-29', DateTime(2026, 11, 29, 8, 0)),
        at('3', '2026-11-29', DateTime(2026, 11, 29, 9, 0), status: 'revoked'),
        at('4', '2026-11-29', DateTime(2026, 11, 29, 10, 0), status: 'issued'),
        // Rozkaz bez „dnia" w nagłówku staje pod dniem wydania.
        at('5', '', DateTime(2026, 11, 28, 9, 0)),
      ]);
      expect(groups.map((g) => g.dayKey), ['2026-11-29', '2026-11-28']);
      expect(groups[0].orders.map((o) => o.number), ['3', '2']);
      expect(groups[1].orders.map((o) => o.number), ['5', '1']);
    });
  });

  group('ekran rozkazu', () {
    Future<void> open(WidgetTester tester, String title) async {
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      expect(find.byType(SpecialOrderAcknowledgeScreen), findsOneWidget);
    }

    testWidgets('czekający: pełny dokument i potwierdzenie jak w bramce; po zapisie „Otrzymał"', (tester) async {
      final ids = await seedHistory();
      await pumpList(tester);
      await open(tester, 'Rozkaz S nr 7');

      expect(find.widgetWithText(AppBar, 'Rozkaz S nr 7'), findsOneWidget);
      expect(tester.widget<SpecialOrderDocument>(find.byType(SpecialOrderDocument)).order.id, ids['7']);
      expect(tester.widget<FilledButton>(_filledButton(_confirmLabel)).onPressed, isNull);

      clock = DateTime(2026, 11, 29, 14, 9);
      await tester.tap(find.text(_matchesRadio));
      await tester.pump();
      await tester.tap(_filledButton(_confirmLabel));
      await tester.pumpAndSettle();

      final saved = (await firestore.collection('special_orders').doc(ids['7']).get()).data()!;
      expect(saved['status'], 'acknowledged');
      expect(saved['acknowledgedByName'], 'Jan Kowalski');
      expect(find.text(_confirmLabel), findsNothing);
      expect(find.text(_matchesRadio), findsNothing);
      // Dokument (podpis) i ramka pod nim mówią to samo.
      expect(find.text('Otrzymał: Jan Kowalski, godz. 14:09'), findsNWidgets(2));

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Czekają na potwierdzenie (1)'), findsOneWidget);
    });

    testWidgets('czekający: błąd zapisu zostawia rozkaz niepotwierdzony, z ponowieniem', (tester) async {
      final id = await service.issue(testOrder());
      await pumpList(tester);
      await open(tester, 'Rozkaz S nr 7');
      service.onAcknowledge = (_) async => throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');

      await tester.tap(find.text(_matchesRadio));
      await tester.pump();
      await tester.tap(_filledButton(_confirmLabel));
      await tester.pumpAndSettle();

      expect(find.text('Rozkaz NIE jest potwierdzony'), findsOneWidget);
      expect(find.text('Brak sieci — spróbuj ponownie.'), findsOneWidget);
      expect(find.text('Otrzymał: Kowalski — czeka na potwierdzenie'), findsOneWidget);
      expect((await service.get(id))!.status, SpecialOrderStatus.issued);

      service.onAcknowledge = null;
      await tester.tap(_filledButton('Spróbuj ponownie'));
      await tester.pumpAndSettle();
      expect((await service.get(id))!.status, SpecialOrderStatus.acknowledged);
      expect(find.text('Rozkaz NIE jest potwierdzony'), findsNothing);
    });

    testWidgets('potwierdzony: „Otrzymał …, godz. …", bez akcji', (tester) async {
      await seedHistory();
      await pumpList(tester);
      await open(tester, 'Rozkaz S nr 5');

      expect(find.text('Otrzymał: Jan Kowalski, godz. 09:02'), findsNWidgets(2));
      expect(find.text('Treść i odbiór rozkazu potwierdzone.'), findsOneWidget);
      expect(find.text(_confirmLabel), findsNothing);
      expect(find.byType(CheckboxListTile), findsNothing);
    });

    testWidgets('odwołany: informacja o odwołaniu nad przekreśloną treścią, bez akcji', (tester) async {
      await seedHistory();
      await pumpList(tester);
      await open(tester, 'Rozkaz S nr 6');

      final info = find.text('ROZKAZ ODWOŁANY — nie obowiązuje');
      expect(info, findsOneWidget);
      expect(find.text('Odwołał: Nowak, godz. 10:30'), findsOneWidget);
      expect(find.text('Powód: pomyłka'), findsOneWidget);
      expect(_top(tester, info), lessThan(_top(tester, find.byType(SpecialOrderDocument))));

      final clause = tester.widget<Text>(find.textContaining('przejechać przez wskazujące sygnał'));
      expect(clause.style!.decoration, TextDecoration.lineThrough);
      expect(find.text(_confirmLabel), findsNothing);
      expect(find.byType(CheckboxListTile), findsNothing);
    });

    testWidgets('rozkaz odwołany, gdy maszynista ma go otwartego, od razu traci akcję potwierdzenia', (tester) async {
      final id = await service.issue(testOrder());
      await pumpList(tester);
      await open(tester, 'Rozkaz S nr 7');
      expect(find.text(_confirmLabel), findsOneWidget);

      await service.revoke(id, byUid: 'dysp1', byName: 'Nowak', at: DateTime(2026, 11, 29, 15, 0));
      await tester.pumpAndSettle();

      expect(find.text(_confirmLabel), findsNothing);
      expect(find.text('ROZKAZ ODWOŁANY — nie obowiązuje'), findsOneWidget);
    });

    testWidgets('nieznany rozkaz: komunikat zamiast pustego ekranu', (tester) async {
      provider.bind('masz1', 'Jan Kowalski');
      await tester.pumpWidget(
        MaterialApp(home: SpecialOrderAcknowledgeScreen(orderId: 'nie-ma', provider: provider)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Tego rozkazu nie ma już na liście.'), findsOneWidget);
    });
  });
}
