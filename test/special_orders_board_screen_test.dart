import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/special_order.dart';
import 'package:maszynista_metra/models/special_order_template.dart';
import 'package:maszynista_metra/screens/special_order_issue_screen.dart';
import 'package:maszynista_metra/screens/special_orders_board_screen.dart';
import 'package:maszynista_metra/services/auth_service.dart';
import 'package:maszynista_metra/services/special_order_sync_service.dart';
import 'package:maszynista_metra/widgets/special_order_document.dart';
import 'package:maszynista_metra/widgets/special_order_form/active_shift_picker.dart';
import 'package:maszynista_metra/widgets/special_order_form/order_clause_editor.dart';

import 'special_order_issuing_support.dart';

Future<void> _pumpBoard(
  WidgetTester tester, {
  required SpecialOrderSyncService service,
  FakeShiftRepository? shifts,
  AppUser? issuer,
  DateTime Function()? now,
  bool settle = true,
}) async {
  useTallScreen(tester, height: 3000);
  await tester.pumpWidget(
    MaterialApp(
      home: SpecialOrdersBoardScreen(
        service: service,
        shiftRepository: shifts ?? FakeShiftRepository(const []),
        issuer: issuer ?? testDispatcher(),
        now: now ?? () => kTestNow,
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

Finder _row(String id) => find.byKey(ValueKey('order-row-$id'));

Finder _inRow(String id, String text) => find.descendant(of: _row(id), matching: find.text(text));

void main() {
  late FakeFirebaseFirestore firestore;
  late SpecialOrderSyncService service;

  setUp(() {
    firestore = FakeFirebaseFirestore();
    service = SpecialOrderSyncService(firestore: firestore);
  });

  group('czyste reguły tablicy', () {
    test('nieprzyjęte na górze (najdłużej czekający pierwszy), pod nimi reszta od najnowszych', () {
      SpecialOrder at(String number, int minute, SpecialOrderStatus status) => SpecialOrder.fromFirestore(number, {
            ...testOrder(number: number, issuedAt: DateTime(2026, 11, 29, 14, minute)).toFirestore(),
            'status': status.code,
          });
      final sorted = sortSpecialOrdersForBoard([
        at('1', 0, SpecialOrderStatus.acknowledged),
        at('2', 1, SpecialOrderStatus.issued),
        at('3', 2, SpecialOrderStatus.revoked),
        at('4', 3, SpecialOrderStatus.issued),
        at('5', 4, SpecialOrderStatus.acknowledged),
      ]);
      expect(sorted.map((o) => o.number), ['2', '4', '5', '3', '1']);
    });

    test('rozkaz jest „długo nieprzyjęty" dopiero po ponad 3 minutach i tylko dopóki czeka', () {
      final order = testOrder(issuedAt: DateTime(2026, 11, 29, 14, 0));
      expect(isSpecialOrderOverdue(order, DateTime(2026, 11, 29, 14, 3)), isFalse);
      expect(isSpecialOrderOverdue(order, DateTime(2026, 11, 29, 14, 3, 1)), isTrue);
      final acknowledged = SpecialOrder.fromFirestore('x', {...order.toFirestore(), 'status': 'acknowledged'});
      expect(isSpecialOrderOverdue(acknowledged, DateTime(2026, 11, 29, 18, 0)), isFalse);
      expect(specialOrderWaiting(acknowledged, DateTime(2026, 11, 29, 18, 0)), isNull);
      // Zegar wydającego spóźniony względem godziny wydania — nie „minus 2 min".
      expect(specialOrderWaiting(order, DateTime(2026, 11, 29, 13, 58)), Duration.zero);
    });

    test('czas oczekiwania słowami', () {
      expect(formatOrderWaiting(const Duration(seconds: 40)), 'niecałą minutę');
      expect(formatOrderWaiting(const Duration(minutes: 4, seconds: 59)), '4 min');
      expect(formatOrderWaiting(const Duration(hours: 1, minutes: 12)), '1 godz. 12 min');
    });

    test('komunikat o potwierdzeniu: rodzaj, numer, kto i o której', () {
      final acknowledged = SpecialOrder.fromFirestore('x', {
        ...testOrder().toFirestore(),
        'status': 'acknowledged',
        'acknowledgedByName': 'Jan Kowalski',
        'acknowledgedAt': testOrder(issuedAt: DateTime(2026, 11, 29, 14, 7)).toFirestore()['issuedAt'],
      });
      expect(specialOrderAcknowledgedMessage(acknowledged), 'Rozkaz S nr 7 potwierdzony przez Jan Kowalski o 14:07');
    });

    test('błąd odczytu nigdy nie brzmi jak „brak rozkazów"', () {
      expect(describeSpecialOrderLoadError(firestoreError('permission-denied')), 'Brak uprawnień do podglądu rozkazów.');
      expect(describeSpecialOrderLoadError(firestoreError('unavailable')), contains('Stan rozkazów jest nieznany'));
      expect(describeSpecialOrderLoadError(StateError('x')), isNot(contains('Brak rozkazów')));
    });
  });

  group('stany tablicy', () {
    testWidgets('ładowanie: kółko i opis; po 10 s bez odpowiedzi — informacja i „Ponów"', (tester) async {
      final never = StreamController<List<SpecialOrder>>();
      addTearDown(never.close);
      final scripted = ScriptedStreamService(firestore, [never.stream]);
      await _pumpBoard(tester, service: scripted, settle: false);

      expect(find.text('Wczytuję rozkazy…'), findsOneWidget);
      expect(find.textContaining('Brak rozkazów'), findsNothing);

      await tester.pump(const Duration(seconds: 11));
      expect(find.textContaining('Serwer nie odpowiada'), findsOneWidget);
      expect(find.textContaining('Brak rozkazów'), findsNothing);

      // Ponowienie zakłada nowy nasłuch (tym razem prawdziwy, pusty).
      await tester.tap(find.text('Ponów'));
      await tester.pumpAndSettle();
      expect(scripted.watchCalls, 2);
      expect(find.text('Brak rozkazów wydanych 29.11.2026.'), findsOneWidget);
    });

    testWidgets('błąd strumienia: komunikat z ponowieniem, a nie „brak rozkazów" ani stara lista', (tester) async {
      await service.issue(testOrder(number: '7'));
      final failing = StreamController<List<SpecialOrder>>();
      addTearDown(failing.close);
      final scripted = ScriptedStreamService(firestore, [failing.stream]);
      await _pumpBoard(tester, service: scripted, settle: false);

      failing.add([SpecialOrder.fromFirestore('stary', testOrder(number: '99').toFirestore())]);
      await tester.pumpAndSettle();
      expect(find.textContaining('S nr 99'), findsOneWidget);

      failing.addError(firestoreError('unavailable'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Nie udało się wczytać rozkazów'), findsOneWidget);
      expect(find.textContaining('Brak rozkazów'), findsNothing);
      // Lista sprzed błędu znika — jej stany mogłyby być już nieprawdziwe.
      expect(find.textContaining('S nr 99'), findsNothing);

      await tester.tap(find.text('Ponów'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Nie udało się wczytać rozkazów'), findsNothing);
      expect(find.textContaining('S nr 7'), findsOneWidget);
    });

    testWidgets('pusto: wprost „Brak rozkazów wydanych …"', (tester) async {
      await _pumpBoard(tester, service: service);
      expect(find.text('Brak rozkazów wydanych 29.11.2026.'), findsOneWidget);
      expect(find.text('29.11.2026 (dziś)'), findsOneWidget);
    });

    testWidgets('konto bez uprawnienia nie widzi tablicy ani przycisku wydawania', (tester) async {
      await service.issue(testOrder());
      await _pumpBoard(tester, service: service, issuer: testDriver());
      expect(find.textContaining('nie ma uprawnienia do wydawania rozkazów'), findsOneWidget);
      expect(find.byKey(const ValueKey('issue-order')), findsNothing);
      expect(find.textContaining('S nr 7'), findsNothing);
    });
  });

  group('wiersze', () {
    testWidgets('rodzaj i numer, pociąg, adresat, godzina, stan; nieprzyjęte na górze, długo nieprzyjęty wyróżniony', (
      tester,
    ) async {
      final acknowledged = await service.issue(
        testOrder(number: '5', recipientName: 'Ewa Zielińska', trainLabel: '8/31', issuedAt: DateTime(2026, 11, 29, 13, 50)),
      );
      await service.acknowledge(acknowledged, receiverName: 'Ewa Zielińska', at: DateTime(2026, 11, 29, 13, 51));
      final fresh = await service.issue(testOrder(number: '7', issuedAt: DateTime(2026, 11, 29, 14, 4)));
      final overdue = await service.issue(
        testOrder(kind: SpecialOrderKind.o, number: '2', trainLabel: '3/7', issuedAt: DateTime(2026, 11, 29, 14, 0)),
      );
      await _pumpBoard(tester, service: service);

      expect(_inRow(fresh, 'S nr 7 · poc. 5/23'), findsOneWidget);
      expect(_inRow(fresh, 'Adresat: Jan Kowalski · M1 · wydał Anna Nowak, godz. 14:04'), findsOneWidget);
      expect(_inRow(fresh, 'Czeka na potwierdzenie'), findsOneWidget);
      expect(_inRow(fresh, 'Czeka na potwierdzenie od: 1 min'), findsOneWidget);

      // Ponad 3 minuty bez potwierdzenia: ostrzeżenie słowem i ikoną.
      expect(_inRow(overdue, 'O nr 2 · poc. 3/7'), findsOneWidget);
      expect(_inRow(overdue, 'Brak potwierdzenia od: 5 min'), findsOneWidget);
      expect(find.descendant(of: _row(overdue), matching: find.byIcon(Icons.warning_amber_rounded)), findsOneWidget);
      expect(find.descendant(of: _row(fresh), matching: find.byIcon(Icons.warning_amber_rounded)), findsNothing);

      expect(_inRow(acknowledged, 'Potwierdzony'), findsOneWidget);
      expect(_inRow(acknowledged, 'Otrzymał Ewa Zielińska, godz. 13:51'), findsOneWidget);

      // Kolejność: najdłużej czekający, potem świeży, na końcu potwierdzony.
      final ys = [for (final id in [overdue, fresh, acknowledged]) tester.getTopLeft(_row(id)).dy];
      expect(ys[0], lessThan(ys[1]));
      expect(ys[1], lessThan(ys[2]));
      expect(find.text('Czeka na potwierdzenie: 2 z 3'), findsOneWidget);
    });

    testWidgets('czas oczekiwania rośnie sam, bez nowych danych z bazy', (tester) async {
      var now = kTestNow;
      final id = await service.issue(testOrder(issuedAt: DateTime(2026, 11, 29, 14, 4)));
      await _pumpBoard(tester, service: service, now: () => now);
      expect(_inRow(id, 'Czeka na potwierdzenie od: 1 min'), findsOneWidget);

      now = DateTime(2026, 11, 29, 14, 9);
      await tester.pump(const Duration(seconds: 21));
      expect(_inRow(id, 'Brak potwierdzenia od: 5 min'), findsOneWidget);
    });

    testWidgets('wybór dnia pokazuje rozkazy z historii', (tester) async {
      await service.issue(testOrder(number: '7'));
      await service.issue(
        testOrder(number: '3', orderDate: '2026-11-28', issuedAt: DateTime(2026, 11, 28, 22, 0)),
      );
      await _pumpBoard(tester, service: service);
      expect(find.textContaining('S nr 7'), findsOneWidget);
      expect(find.textContaining('S nr 3'), findsNothing);

      await tester.tap(find.byTooltip('Poprzedni dzień'));
      await tester.pumpAndSettle();
      expect(find.text('28.11.2026'), findsOneWidget);
      expect(find.textContaining('S nr 3'), findsOneWidget);
      expect(find.textContaining('S nr 7'), findsNothing);

      await tester.tap(find.text('Dziś'));
      await tester.pumpAndSettle();
      expect(find.textContaining('S nr 7'), findsOneWidget);
    });
  });

  group('na żywo', () {
    testWidgets('potwierdzenie przy otwartej tablicy: komunikat i zmiana wiersza', (tester) async {
      final id = await service.issue(testOrder());
      await _pumpBoard(tester, service: service);
      expect(_inRow(id, 'Czeka na potwierdzenie'), findsOneWidget);
      // Pierwszy odczyt niczego nie ogłasza.
      expect(find.byType(SnackBar), findsNothing);

      await service.acknowledge(id, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 14, 7));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));

      expect(find.text('Rozkaz S nr 7 potwierdzony przez Jan Kowalski o 14:07'), findsOneWidget);
      expect(_inRow(id, 'Potwierdzony'), findsOneWidget);
      expect(_inRow(id, 'Otrzymał Jan Kowalski, godz. 14:07'), findsOneWidget);
      expect(_inRow(id, 'Czeka na potwierdzenie'), findsNothing);
      expect(find.text('Wszystkie rozkazy przyjęte lub odwołane (1)'), findsOneWidget);
    });

    testWidgets('rozkaz potwierdzony już przed otwarciem tablicy nie jest ogłaszany', (tester) async {
      final id = await service.issue(testOrder());
      await service.acknowledge(id, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 14, 7));
      await _pumpBoard(tester, service: service);
      // Nowy rozkaz innego dyspozytora wywołuje kolejny odczyt — nadal cisza.
      await service.issue(testOrder(number: '8', issuedByUid: 'dysp2'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      expect(find.byType(SnackBar), findsNothing);
      expect(find.textContaining('S nr 8'), findsOneWidget);
    });

    testWidgets('odwołanie z tablicy: potwierdzenie z powodem, zapis z własnym uid, stan widać od razu', (tester) async {
      // Rozkaz wydał inny dyspozytor — odwołuje zalogowany, swoim uid.
      final id = await service.issue(testOrder(issuedByUid: 'dysp-poprzedni', issuedByName: 'Poprzednik'));
      await _pumpBoard(tester, service: service, issuer: testDispatcher(uid: 'dysp1'));

      await tester.tap(_row(id));
      await tester.pumpAndSettle();
      expect(find.byType(SpecialOrderDetailScreen), findsOneWidget);
      // Pełny dokument — ten sam tekst, który ma maszynista.
      expect(
        specialOrderLines(tester.widget<SpecialOrderDocument>(find.byType(SpecialOrderDocument)).order),
        specialOrderLines((await service.get(id))!),
      );

      await tester.tap(find.byKey(const ValueKey('revoke-order')));
      await tester.pumpAndSettle();
      expect(find.text('Odwołać rozkaz S nr 7?'), findsOneWidget);
      // Rozmyślenie się niczego nie zapisuje.
      await tester.tap(find.text('Nie odwołuj'));
      await tester.pumpAndSettle();
      expect((await service.get(id))!.status, SpecialOrderStatus.issued);

      await tester.tap(find.byKey(const ValueKey('revoke-order')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('revoke-reason')), ' pomyłka w numerze toru ');
      await tester.tap(find.byKey(const ValueKey('revoke-confirm')));
      await tester.pumpAndSettle();

      final raw = (await firestore.collection('special_orders').doc(id).get()).data()!;
      expect(raw['status'], 'revoked');
      expect(raw['revokedByUid'], 'dysp1');
      expect(raw['revokedByName'], 'Anna Nowak');
      expect(raw['revokeReason'], 'pomyłka w numerze toru');
      final revoked = (await service.get(id))!;
      expect(revoked.revokedAt, kTestNow);
      // Treść i „Wydał" nietknięte.
      expect(revoked.issuedByUid, 'dysp-poprzedni');
      expect(revoked.clauses.single.text, testOrder().clauses.single.text);

      expect(find.text('ODWOŁANY: Anna Nowak, godz. 14:05 — pomyłka w numerze toru'), findsOneWidget);
      expect(find.byKey(const ValueKey('revoke-order')), findsNothing);
      expect(find.text('Odwołany'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(_inRow(id, 'Odwołany'), findsOneWidget);
      expect(_inRow(id, 'Odwołał Anna Nowak, godz. 14:05 — pomyłka w numerze toru'), findsOneWidget);
    });

    testWidgets('odwołanie bez powodu też przechodzi (powód opcjonalny)', (tester) async {
      final id = await service.issue(testOrder());
      await _pumpBoard(tester, service: service);
      await tester.tap(_row(id));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('revoke-order')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('revoke-confirm')));
      await tester.pumpAndSettle();

      final revoked = (await service.get(id))!;
      expect(revoked.status, SpecialOrderStatus.revoked);
      expect(revoked.revokeReason, '');
      expect(revoked.revokedByUid, 'dysp1');
    });

    testWidgets('nieudane odwołanie: widoczny błąd, rozkaz dalej obowiązuje, „Ponów" nie pyta o powód drugi raz', (
      tester,
    ) async {
      final controllable = ControllableOrderService(firestore)..revokeErrors.add(firestoreError('unavailable'));
      final id = await controllable.issue(testOrder());
      await _pumpBoard(tester, service: controllable);
      await tester.tap(_row(id));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('revoke-order')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('revoke-reason')), 'pomyłka');
      await tester.tap(find.byKey(const ValueKey('revoke-confirm')));
      await tester.pumpAndSettle();

      expect(find.text('Rozkaz NIE został odwołany. Brak sieci — spróbuj ponownie.'), findsOneWidget);
      expect((await controllable.get(id))!.status, SpecialOrderStatus.issued);
      expect(find.text('Czeka na potwierdzenie'), findsOneWidget);

      await tester.tap(find.text('Ponów odwołanie'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(controllable.revokeCalls, 2);
      final revoked = (await controllable.get(id))!;
      expect(revoked.status, SpecialOrderStatus.revoked);
      expect(revoked.revokeReason, 'pomyłka');
      expect(find.byKey(const ValueKey('revoke-error')), findsNothing);
    });

    testWidgets('szczegóły odświeżają się na żywo: potwierdzenie maszynisty widać bez wychodzenia', (tester) async {
      final id = await service.issue(testOrder());
      await _pumpBoard(tester, service: service);
      await tester.tap(_row(id));
      await tester.pumpAndSettle();
      expect(find.textContaining('Czeka na potwierdzenie — Jan Kowalski'), findsOneWidget);

      await service.acknowledge(id, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 14, 7));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));

      expect(find.text('Otrzymał: Jan Kowalski, godz. 14:07'), findsOneWidget);
      expect(find.text('Potwierdzony'), findsOneWidget);
      // Baner stanu na szczegółach i komunikat tablicy pod spodem.
      expect(find.text('Rozkaz S nr 7 potwierdzony przez Jan Kowalski o 14:07'), findsWidgets);
      // Potwierdzony rozkaz nadal można odwołać (np. „ruch dwukierunkowy do odwołania").
      expect(find.byKey(const ValueKey('revoke-order')), findsOneWidget);
    });
  });

  group('układ', () {
    testWidgets('wąski telefon: wiersz tablicy mieści się bez przepełnień (stan spada pod tytuł)', (tester) async {
      final id = await service.issue(
        testOrder(
          number: '107',
          trainLabel: '12/082',
          recipientName: 'Maksymilian Brzęczyszczykiewicz-Długi',
          issuedAt: DateTime(2026, 11, 29, 13, 0),
        ),
      );
      await _pumpBoard(tester, service: service);
      useTallScreen(tester, width: 360, height: 3000);
      await tester.pumpAndSettle();
      // Przepełnienie układu zgłosiłoby wyjątek.
      expect(tester.takeException(), isNull);
      expect(_inRow(id, 'Brak potwierdzenia od: 1 godz. 5 min'), findsOneWidget);
      expect(_inRow(id, 'Czeka na potwierdzenie'), findsOneWidget);
    });

    testWidgets('wąski ekran: szczegóły rozkazu z akcjami mieszczą się bez przepełnień', (tester) async {
      // 480, nie 360: nagłówek wspólnego SpecialOrderDocument (jądro) trzyma
      // etykietę stanu w jednej linii, a czcionka testowa ma znaki szerokie
      // na 1 em — przy 360 px przepełniałby się sam dokument, nie ten ekran.
      final id = await service.issue(testOrder(issuedAt: DateTime(2026, 11, 29, 13, 0)));
      await _pumpBoard(tester, service: service);
      useTallScreen(tester, width: 480, height: 3000);
      await tester.tap(_row(id));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Brak potwierdzenia od: 1 godz. 5 min.'), findsOneWidget);
      expect(find.byKey(const ValueKey('revoke-order')), findsOneWidget);
      expect(find.byKey(const ValueKey('issue-same')), findsOneWidget);
    });
  });

  group('przejścia do wydawania', () {
    testWidgets('„Wydaj rozkaz" otwiera pusty formularz; po wydaniu rozkaz jest na tablicy', (tester) async {
      final shifts = FakeShiftRepository([
        testShift('sh-kowalski', uid: 'masz1', driver: 'Jan Kowalski', obieg: '5', train: '23'),
      ]);
      await _pumpBoard(tester, service: service, shifts: shifts);
      useTallScreen(tester);

      await tester.tap(find.byKey(const ValueKey('issue-order')));
      await tester.pumpAndSettle();
      expect(find.byType(SpecialOrderIssueScreen), findsOneWidget);

      await tester.tap(find.byKey(activeShiftTileKey('sh-kowalski')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(orderClauseKey('s1b')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('issue-submit')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('issue-confirm')));
      await tester.pumpAndSettle();

      expect(find.byType(SpecialOrderDetailScreen), findsOneWidget);
      // „Wstecz" ze szczegółów wraca na tablicę, nie do wypełnionego formularza.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(SpecialOrderIssueScreen), findsNothing);
      expect(find.text('S nr 1 · poc. 5/23'), findsOneWidget);
    });

    testWidgets('„Wydaj taki sam innemu pociągowi" otwiera formularz z treścią i bez adresata', (tester) async {
      final shifts = FakeShiftRepository([
        testShift('sh-zielinski', uid: 'masz2', driver: 'Ewa Zielińska', obieg: '8', train: '31'),
      ]);
      final id = await service.issue(
        testOrder(
          number: '7',
          clauses: [SpecialOrderClause.fromTemplate(kSpecialOrderTemplateS, 's2b', values: {'stacja': 'A7'})],
        ),
      );
      await _pumpBoard(tester, service: service, shifts: shifts);
      useTallScreen(tester);
      await tester.tap(_row(id));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('issue-same')));
      await tester.pumpAndSettle();

      final issue = tester.widget<SpecialOrderIssueScreen>(find.byType(SpecialOrderIssueScreen));
      expect(issue.copyFrom?.id, id);
      expect(find.textContaining('Treść przeniesiona z rozkazu S nr 7'), findsOneWidget);
      expect(find.text('Adresat'), findsNothing);
      final preview = tester.widget<SpecialOrderDocument>(find.byKey(const ValueKey('order-preview'))).order;
      expect(preview.clauses.single.text, 'na stację metra A7');
      // Numer z podpowiedzi (7 zajęty → 8), adresat do wybrania.
      expect(preview.number, '8');
      expect(preview.recipientUid, '');
    });
  });
}
