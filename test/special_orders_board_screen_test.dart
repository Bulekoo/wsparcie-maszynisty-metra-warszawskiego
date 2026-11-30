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
import 'package:maszynista_metra/widgets/special_order_form/day_orders_watch.dart';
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

/// Szczegóły rozkazu otwarte nad pustym ekranem — „wstecz" ma dokąd wrócić.
Future<void> _pumpDetail(
  WidgetTester tester, {
  required SpecialOrderSyncService service,
  required String orderId,
  SpecialOrder? initialOrder,
  AppUser? issuer,
  DateTime Function()? now,
  bool settle = true,
}) async {
  useTallScreen(tester, height: 3000);
  await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('tablica'))));
  tester.state<NavigatorState>(find.byType(Navigator)).push(
        MaterialPageRoute<void>(
          builder: (_) => SpecialOrderDetailScreen(
            orderId: orderId,
            orderDate: kTestToday,
            initialOrder: initialOrder,
            service: service,
            issuer: issuer ?? testDispatcher(),
            now: now ?? () => kTestNow,
          ),
        ),
      );
  // Bez danych kręci się kółko postępu — wtedy nie czekamy na „spokój".
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }
}

SpecialOrder _withStatus(SpecialOrder order, String id, Map<String, Object?> fields) =>
    SpecialOrder.fromFirestore(id, {...order.toFirestore(), ...fields});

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
      // Miejsce i pociąg: numeracja jest osobna dla M1, M2 i STP.
      expect(
        specialOrderAcknowledgedMessage(acknowledged),
        'Rozkaz S nr 7 (M1, poc. 5/23) potwierdzony przez Jan Kowalski o 14:07',
      );
      final m2 = SpecialOrder.fromFirestore('y', {...acknowledged.toFirestore(), 'place': 'M2'});
      expect(specialOrderAcknowledgedMessage(m2), startsWith('Rozkaz S nr 7 (M2, poc. 5/23)'));
    });

    test('błąd odczytu nigdy nie brzmi jak „brak rozkazów"', () {
      expect(describeSpecialOrderLoadError(firestoreError('permission-denied')), 'Brak uprawnień do podglądu rozkazów.');
      expect(describeSpecialOrderLoadError(firestoreError('unavailable')), contains('Stan rozkazów jest nieznany'));
      expect(describeSpecialOrderLoadError(StateError('x')), isNot(contains('Brak rozkazów')));
    });
  });

  group('stany tablicy', () {
    testWidgets('ładowanie: kółko i opis; po 10 s bez odpowiedzi — informacja i „Ponów"', (tester) async {
      final never = StreamController<SpecialOrdersSnapshot>();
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
      // Tablica „dziś" słucha też poprzedniej doby — ponowienie zakłada oba
      // nasłuchy od nowa.
      expect(scripted.watchedDates.where((d) => d == kTestToday), hasLength(2));
      expect(find.text('Brak rozkazów wydanych 29.11.2026.'), findsOneWidget);
    });

    testWidgets('błąd strumienia: komunikat z ponowieniem, a nie „brak rozkazów" ani stara lista', (tester) async {
      await service.issue(testOrder(number: '7'));
      final failing = StreamController<SpecialOrdersSnapshot>();
      addTearDown(failing.close);
      final scripted = ScriptedStreamService(firestore, [failing.stream]);
      await _pumpBoard(tester, service: scripted, settle: false);

      failing.add(serverSnapshot([SpecialOrder.fromFirestore('stary', testOrder(number: '99').toFirestore())]));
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

      expect(_inRow(fresh, 'S nr 7 (M1) · poc. 5/23'), findsOneWidget);
      expect(_inRow(fresh, 'Adresat: Jan Kowalski · wydał Anna Nowak, godz. 14:04'), findsOneWidget);
      expect(_inRow(fresh, 'Czeka na potwierdzenie'), findsOneWidget);
      expect(_inRow(fresh, 'Czeka na potwierdzenie od: 1 min'), findsOneWidget);

      // Ponad 3 minuty bez potwierdzenia: ostrzeżenie słowem i ikoną.
      expect(_inRow(overdue, 'O nr 2 (M1) · poc. 3/7'), findsOneWidget);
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
      final old = await service.issue(
        testOrder(number: '3', orderDate: '2026-11-28', issuedAt: DateTime(2026, 11, 28, 22, 0)),
      );
      // Wczorajszy, potwierdzony dawno — nie przechodzi na tablicę „dziś".
      await service.acknowledge(old, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 28, 22, 1));
      await _pumpBoard(tester, service: service);
      expect(find.textContaining('S nr 7'), findsOneWidget);
      expect(find.textContaining('S nr 3'), findsNothing);

      await tester.tap(find.byTooltip('Poprzedni dzień'));
      await tester.pumpAndSettle();
      expect(find.text('28.11.2026'), findsOneWidget);
      expect(find.textContaining('S nr 3'), findsOneWidget);
      expect(find.textContaining('S nr 7'), findsNothing);
      // Widok historii nie ma sekcji „Z poprzedniej doby".
      expect(find.byKey(const ValueKey('board-previous-title')), findsNothing);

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

      expect(find.text('Rozkaz S nr 7 (M1, poc. 5/23) potwierdzony przez Jan Kowalski o 14:07'), findsOneWidget);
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
      expect(find.text('Odwołać rozkaz S nr 7 (M1, poc. 5/23)?'), findsOneWidget);
      // Cudzy rozkaz — wyraźne ostrzeżenie, kto go wydał.
      expect(find.byKey(const ValueKey('revoke-warn-other-issuer')), findsOneWidget);
      expect(find.textContaining('Ten rozkaz wydał Poprzednik, nie Ty'), findsOneWidget);
      expect(find.byKey(const ValueKey('revoke-warn-acknowledged')), findsNothing);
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
      // Baner stanu na szczegółach i — osobno — komunikat tablicy pod spodem.
      const message = 'Rozkaz S nr 7 (M1, poc. 5/23) potwierdzony przez Jan Kowalski o 14:07';
      expect(find.descendant(of: find.byKey(const ValueKey('order-status')), matching: find.text(message)), findsOneWidget);
      expect(find.descendant(of: find.byType(SnackBar), matching: find.text(message)), findsOneWidget);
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
      // Tablica bez filtra miejsca — formularz każe wybrać miejsce samemu.
      expect(tester.widget<SpecialOrderIssueScreen>(find.byType(SpecialOrderIssueScreen)).initialPlace, isNull);
      await tester.tap(find.byKey(const ValueKey('order-place-M1')));
      await tester.pumpAndSettle();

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
      expect(find.text('S nr 1 (M1) · poc. 5/23'), findsOneWidget);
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

  group('czyste reguły: poprzednia doba', () {
    test('z poprzedniej doby zostają czekające i potwierdzone < 12 h temu; odwołane i starsze — nie', () {
      final now = DateTime(2026, 11, 30, 0, 1);
      final base = testOrder(orderDate: '2026-11-29', issuedAt: DateTime(2026, 11, 29, 9, 0));
      Map<String, Object?> ack(DateTime at) => {
            'status': 'acknowledged',
            'acknowledgedByName': 'Jan Kowalski',
            'acknowledgedAt': testOrder(issuedAt: at).toFirestore()['issuedAt'],
          };
      final waiting = _withStatus(base, 'w', const {});
      final freshAck = _withStatus(base, 'a1', ack(DateTime(2026, 11, 29, 12, 2)));
      final oldAck = _withStatus(base, 'a2', ack(DateTime(2026, 11, 29, 12, 0)));
      final revoked = _withStatus(base, 'r', const {'status': 'revoked'});
      expect(specialOrdersCarriedOver([waiting, freshAck, oldAck, revoked], now).map((o) => o.id), ['w', 'a1']);
    });

    test('etykieta rozkazu zawiera miejsce i pociąg', () {
      expect(specialOrderLabel(testOrder(place: SpecialOrderPlace.stp, number: '3', trainLabel: '12/082')),
          'S nr 3 (STP, poc. 12/082)');
    });
  });

  group('brak połączenia', () {
    testWidgets('lista z pamięci urządzenia: baner słowami i ikoną; pusta NIE mówi „Brak rozkazów"', (tester) async {
      final day = StreamController<SpecialOrdersSnapshot>();
      addTearDown(day.close);
      final scripted = ControllableOrderService(firestore)
        ..dayStream = (date, call) => date == kTestToday ? day.stream : null;
      await _pumpBoard(tester, service: scripted, settle: false);

      day.add(cacheSnapshot(const []));
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('board-offline')), findsOneWidget);
      expect(find.text(kSpecialOrdersOfflineNotice), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('board-offline')), matching: find.byIcon(Icons.cloud_off)),
          findsOneWidget);
      expect(find.textContaining('Brak rozkazów'), findsNothing);
      expect(find.textContaining('Nie udało się pobrać listy z serwera'), findsOneWidget);

      final order = SpecialOrder.fromFirestore('o1', testOrder().toFirestore());
      day.add(cacheSnapshot([order]));
      await tester.pumpAndSettle();
      expect(_row('o1'), findsOneWidget);
      expect(find.byKey(const ValueKey('board-offline')), findsOneWidget);

      day.add(serverSnapshot([order]));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('board-offline')), findsNothing);
    });
  });

  group('północ', () {
    testWidgets('tablica „dziś" sama przechodzi na nową dobę i zostawia wczorajsze wymagające uwagi', (tester) async {
      var now = DateTime(2026, 11, 29, 23, 59);
      final waiting = await service.issue(testOrder(number: '5', issuedAt: DateTime(2026, 11, 29, 23, 50)));
      final recentAck = await service.issue(testOrder(number: '6', issuedAt: DateTime(2026, 11, 29, 22, 0)));
      await service.acknowledge(recentAck, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 22, 1));
      final oldAck = await service.issue(testOrder(number: '7', issuedAt: DateTime(2026, 11, 29, 9, 0)));
      await service.acknowledge(oldAck, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 9, 1));
      final revoked = await service.issue(testOrder(number: '8', issuedAt: DateTime(2026, 11, 29, 23, 0)));
      await service.revoke(revoked, byUid: 'dysp1', byName: 'Anna Nowak', at: DateTime(2026, 11, 29, 23, 1));
      final tonight = await service.issue(
        testOrder(number: '1', orderDate: '2026-11-30', issuedAt: DateTime(2026, 11, 30, 0, 0, 30)),
      );
      await _pumpBoard(tester, service: service, now: () => now);
      expect(find.text('29.11.2026 (dziś)'), findsOneWidget);
      expect(_row(tonight), findsNothing);

      now = DateTime(2026, 11, 30, 0, 1);
      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();

      expect(find.text('30.11.2026 (dziś)'), findsOneWidget);
      expect(find.byKey(const ValueKey('board-rollover')), findsOneWidget);
      expect(find.textContaining('Minęła północ'), findsOneWidget);
      expect(_row(tonight), findsOneWidget);
      expect(find.text('Z poprzedniej doby (29.11.2026)'), findsOneWidget);
      expect(_row(waiting), findsOneWidget);
      expect(_row(recentAck), findsOneWidget);
      expect(_row(oldAck), findsNothing);
      expect(_row(revoked), findsNothing);
      // Wczorajsze pod dzisiejszymi.
      expect(tester.getTopLeft(_row(waiting)).dy, greaterThan(tester.getTopLeft(_row(tonight)).dy));

      // Potwierdzenie wczorajszego rozkazu po północy też jest ogłaszane.
      await service.acknowledge(waiting, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 30, 0, 2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      expect(find.text('Rozkaz S nr 5 (M1, poc. 5/23) potwierdzony przez Jan Kowalski o 00:02'), findsOneWidget);
    });

    testWidgets('po północy podsumowanie i pusta doba liczą czekające z poprzedniej doby', (tester) async {
      final now = DateTime(2026, 11, 30, 0, 5);
      final waiting = await service.issue(testOrder(number: '5', issuedAt: DateTime(2026, 11, 29, 23, 58)));
      await _pumpBoard(tester, service: service, now: () => now);
      expect(_row(waiting), findsOneWidget);
      expect(
        find.text('Brak rozkazów wydanych 30.11.2026. Niżej, z poprzedniej doby, czeka na potwierdzenie: 1.'),
        findsOneWidget,
      );

      final tonight = await service.issue(
        testOrder(number: '1', orderDate: '2026-11-30', issuedAt: DateTime(2026, 11, 30, 0, 1)),
      );
      await service.acknowledge(tonight, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 30, 0, 2));
      await tester.pumpAndSettle();
      expect(
        find.text('Wszystkie rozkazy przyjęte lub odwołane (1) + czeka z poprzedniej doby: 1 (niżej)'),
        findsOneWidget,
      );
    });

    testWidgets('wybór daty ma granice: najwyżej rok wstecz, nie w przyszłość', (tester) async {
      await _pumpBoard(tester, service: service);
      await tester.tap(find.byKey(const ValueKey('board-date')));
      await tester.pumpAndSettle();
      final picker = tester.widget<DatePickerDialog>(find.byType(DatePickerDialog));
      expect(picker.firstDate, DateTime(2025, 11, 29));
      expect(picker.lastDate, DateTime(2026, 11, 29));
    });
  });

  group('filtr', () {
    testWidgets('wszystkie / moje / miejsce; „Wydaj rozkaz" przy filtrze miejsca otwiera formularz z tym miejscem', (
      tester,
    ) async {
      final mineM1 = await service.issue(testOrder(number: '7'));
      final otherM2 = await service.issue(
        testOrder(number: '7', place: SpecialOrderPlace.m2, issuedByUid: 'dysp2', issuedByName: 'Inny'),
      );
      final mineStp = await service.issue(testOrder(number: '2', place: SpecialOrderPlace.stp));
      await _pumpBoard(tester, service: service);
      for (final id in [mineM1, otherM2, mineStp]) {
        expect(_row(id), findsOneWidget);
      }
      // Ten sam numer na M1 i M2 — tytuły wierszy się różnią.
      expect(_inRow(mineM1, 'S nr 7 (M1) · poc. 5/23'), findsOneWidget);
      expect(_inRow(otherM2, 'S nr 7 (M2) · poc. 5/23'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('board-filter-mine')));
      await tester.pumpAndSettle();
      expect(_row(mineM1), findsOneWidget);
      expect(_row(mineStp), findsOneWidget);
      expect(_row(otherM2), findsNothing);

      await tester.tap(find.byKey(const ValueKey('board-filter-m2')));
      await tester.pumpAndSettle();
      expect(_row(otherM2), findsOneWidget);
      expect(_row(mineM1), findsNothing);
      expect(find.textContaining('filtr „M2"'), findsOneWidget);

      await service.revoke(otherM2, byUid: 'dysp1', byName: 'Anna Nowak', at: kTestNow);
      await tester.tap(find.byKey(const ValueKey('board-filter-stp')));
      await tester.pumpAndSettle();
      expect(_row(mineStp), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('board-filter-m2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('issue-order')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SpecialOrderIssueScreen>(find.byType(SpecialOrderIssueScreen)).initialPlace,
        SpecialOrderPlace.m2,
      );
    });

    testWidgets('filtr przy liście z pamięci urządzenia mówi o filtrze, nie „w pamięci nie ma rozkazów"', (tester) async {
      final day = StreamController<SpecialOrdersSnapshot>();
      addTearDown(day.close);
      final scripted = ControllableOrderService(firestore)
        ..dayStream = (date, call) => date == kTestToday ? day.stream : null;
      await _pumpBoard(tester, service: scripted, settle: false);
      day.add(cacheSnapshot([
        SpecialOrder.fromFirestore('o1', testOrder(issuedByUid: 'dysp2', issuedByName: 'Inny').toFirestore()),
      ]));
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('board-filter-mine')));
      await tester.pumpAndSettle();
      expect(find.textContaining('W pamięci urządzenia nie ma rozkazów'), findsNothing);
      expect(
        find.text('Brak rozkazów dla filtru „Moje" (wszystkich z tego dnia: 1 w pamięci urządzenia — lista może być '
            'niepełna).'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('board-offline')), findsOneWidget);
    });

    testWidgets('pusty wynik filtra mówi o filtrze, nie „brak rozkazów"', (tester) async {
      await service.issue(testOrder(issuedByUid: 'dysp2', issuedByName: 'Inny'));
      await _pumpBoard(tester, service: service);
      await tester.tap(find.byKey(const ValueKey('board-filter-mine')));
      await tester.pumpAndSettle();
      expect(find.text('Brak rozkazów dla filtru „Moje" (wszystkich z tego dnia: 1).'), findsOneWidget);
      expect(find.textContaining('Brak rozkazów wydanych'), findsNothing);
    });
  });

  group('szczegóły: błąd strumienia, usunięty rozkaz, pamięć urządzenia', () {
    testWidgets('błąd strumienia bez znanego rozkazu: komunikat i „Ponów"; ze znanym — baner nad treścią', (tester) async {
      final id = await service.issue(testOrder());
      final failing = StreamController<SpecialOrdersSnapshot>();
      addTearDown(failing.close);
      final scripted = ScriptedStreamService(firestore, [failing.stream]);
      await _pumpDetail(tester, service: scripted, orderId: id, settle: false);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      failing.addError(firestoreError('unavailable'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('detail-load-error')), findsOneWidget);
      expect(find.textContaining('Stan rozkazów jest nieznany'), findsOneWidget);

      await tester.tap(find.text('Ponów'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('detail-load-error')), findsNothing);
      expect(find.byType(SpecialOrderDocument), findsOneWidget);

      // Znany rozkaz i błąd odświeżania: treść zostaje, stan oznaczony jako
      // możliwie nieaktualny.
      final again = StreamController<SpecialOrdersSnapshot>();
      addTearDown(again.close);
      final second = ScriptedStreamService(firestore, [again.stream]);
      await _pumpDetail(tester, service: second, orderId: id, initialOrder: (await service.get(id))!);
      again.addError(firestoreError('unavailable'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('detail-refresh-error')), findsOneWidget);
      expect(find.byType(SpecialOrderDocument), findsOneWidget);
    });

    testWidgets('rozkaz usunięty: „nie ma w bazie" dopiero na podstawie listy z serwera', (tester) async {
      final known = SpecialOrder.fromFirestore('znikniety', testOrder().toFirestore());
      final day = StreamController<SpecialOrdersSnapshot>();
      addTearDown(day.close);
      final scripted = ScriptedStreamService(firestore, [day.stream]);
      await _pumpDetail(tester, service: scripted, orderId: 'znikniety', initialOrder: known);

      day.add(cacheSnapshot(const []));
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('detail-gone')), findsNothing);
      expect(find.byKey(const ValueKey('detail-offline')), findsOneWidget);
      expect(find.byType(SpecialOrderDocument), findsOneWidget);

      day.add(serverSnapshot(const []));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('detail-gone')), findsOneWidget);
      expect(find.text('Tego rozkazu nie ma już w bazie.'), findsOneWidget);
    });
  });

  group('odwołanie: w toku, wynik nieznany, ostrzeżenia', () {
    Future<void> openRevokeDialog(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('revoke-order')));
      await tester.pumpAndSettle();
    }

    testWidgets('w toku: baner „czekam na potwierdzenie serwera" i zablokowane wyjście; potem stan ze strumienia', (
      tester,
    ) async {
      final controllable = ControllableOrderService(firestore)..revokeGate = Completer<void>();
      final id = await controllable.issue(testOrder());
      await _pumpDetail(tester, service: controllable, orderId: id, initialOrder: (await controllable.get(id))!);

      await openRevokeDialog(tester);
      await tester.tap(find.byKey(const ValueKey('revoke-confirm')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('revoke-pending')), findsOneWidget);
      expect(find.text('Odwołuję rozkaz… (czekam na potwierdzenie serwera)'), findsOneWidget);

      // „Wstecz" w trakcie zapisu nie zamyka ekranu — błąd po kilkunastu
      // sekundach nie może przepaść niewidziany.
      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(SpecialOrderDetailScreen), findsOneWidget);
      expect(find.text('Trwa odwołanie rozkazu — poczekaj na odpowiedź serwera.'), findsOneWidget);

      controllable.revokeGate!.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('revoke-pending')), findsNothing);
      expect(find.descendant(of: find.byKey(const ValueKey('order-status')), matching: find.textContaining('Odwołany przez')),
          findsOneWidget);
    });

    testWidgets('limit czasu, odwołanie nie doszło: „nie wiadomo, czy odwołany", „Sprawdź i ponów" odwołuje', (
      tester,
    ) async {
      final controllable = ControllableOrderService(firestore)..revokeErrors.add(TimeoutException('x'));
      final id = await controllable.issue(testOrder());
      await _pumpDetail(tester, service: controllable, orderId: id, initialOrder: (await controllable.get(id))!);

      await openRevokeDialog(tester);
      await tester.enterText(find.byKey(const ValueKey('revoke-reason')), 'pomyłka');
      await tester.tap(find.byKey(const ValueKey('revoke-confirm')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('revoke-unknown')), findsOneWidget);
      expect(find.textContaining('Nie wiadomo, czy rozkaz został odwołany'), findsOneWidget);
      expect(find.textContaining('NIE został odwołany'), findsNothing);
      expect((await controllable.get(id))!.status, SpecialOrderStatus.issued);

      await tester.tap(find.text('Sprawdź i ponów'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      final revoked = (await controllable.get(id))!;
      expect(revoked.status, SpecialOrderStatus.revoked);
      expect(revoked.revokeReason, 'pomyłka');
      expect(find.byKey(const ValueKey('revoke-unknown')), findsNothing);
    });

    testWidgets('limit czasu, odwołanie doszło: ponowienie niczego nie nadpisuje, zostaje pierwszy podpis i godzina', (
      tester,
    ) async {
      var now = kTestNow;
      // Nasłuch milczy po pierwszej liście — o wyniku mówi dopiero ponowienie.
      final day = StreamController<SpecialOrdersSnapshot>();
      addTearDown(day.close);
      final controllable = ControllableOrderService(firestore)
        ..revokeErrors.add(TimeoutException('x'))
        ..revokeWritesBeforeFailing = true;
      final id = await controllable.issue(testOrder());
      final issued = (await controllable.get(id))!;
      controllable.dayStream = (date, call) => day.stream;
      await _pumpDetail(tester, service: controllable, orderId: id, initialOrder: issued, now: () => now);
      day.add(serverSnapshot([issued]));
      await tester.pumpAndSettle();

      await openRevokeDialog(tester);
      await tester.enterText(find.byKey(const ValueKey('revoke-reason')), 'pomyłka');
      await tester.tap(find.byKey(const ValueKey('revoke-confirm')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('revoke-unknown')), findsOneWidget);

      now = DateTime(2026, 11, 29, 14, 7);
      await tester.tap(find.text('Sprawdź i ponów'));
      await tester.pumpAndSettle();
      expect(controllable.revokeCalls, 2);
      final stored = (await controllable.get(id))!;
      expect(stored.status, SpecialOrderStatus.revoked);
      expect(stored.revokedAt, kTestNow);
      expect(stored.revokeReason, 'pomyłka');
      expect(stored.revokedByUid, 'dysp1');

      // Serwer przyjął, nasłuch jeszcze nie pokazał „Odwołany": żadnego
      // przycisku „Odwołaj rozkaz" obok komunikatu o przyjęciu.
      expect(find.text('Serwer przyjął odwołanie rozkazu S nr 7 (M1, poc. 5/23)'), findsOneWidget);
      expect(find.byKey(const ValueKey('revoke-accepted')), findsOneWidget);
      expect(find.byKey(const ValueKey('revoke-order')), findsNothing);
      expect(find.byKey(const ValueKey('revoke-unknown')), findsNothing);

      day.add(serverSnapshot([stored]));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('revoke-accepted')), findsNothing);
      expect(find.byKey(const ValueKey('revoke-by-other')), findsNothing);
      expect(
        find.descendant(of: find.byKey(const ValueKey('order-status')), matching: find.textContaining('o 14:05')),
        findsOneWidget,
      );
    });

    testWidgets('okno odwołania żyje: potwierdzenie i cudze odwołanie przy otwartym oknie są w nim widoczne', (
      tester,
    ) async {
      final id = await service.issue(testOrder());
      await _pumpDetail(tester, service: service, orderId: id, initialOrder: (await service.get(id))!);
      await openRevokeDialog(tester);
      expect(find.byKey(const ValueKey('revoke-warn-acknowledged')), findsNothing);

      await service.acknowledge(id, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 14, 6));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('revoke-warn-acknowledged')), findsOneWidget);

      await service.revoke(id, byUid: 'dysp2', byName: 'Ewa Inna', at: DateTime(2026, 11, 29, 14, 7));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('revoke-warn-already-revoked')), findsOneWidget);
      expect(find.textContaining('Rozkaz odwołał już Ewa Inna (godz. 14:07)'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('revoke-confirm'))).onPressed, isNull);
    });

    testWidgets('w trakcie zapisu odwołał ktoś inny: ekran mówi, że nasze odwołanie nie zostało zapisane', (
      tester,
    ) async {
      final controllable = ControllableOrderService(firestore)..revokeGate = Completer<void>();
      final id = await controllable.issue(testOrder());
      await _pumpDetail(tester, service: controllable, orderId: id, initialOrder: (await controllable.get(id))!);
      await openRevokeDialog(tester);
      await tester.enterText(find.byKey(const ValueKey('revoke-reason')), 'pomyłka');
      await tester.tap(find.byKey(const ValueKey('revoke-confirm')));
      await tester.pump();

      await SpecialOrderSyncService(firestore: firestore)
          .revoke(id, byUid: 'dysp2', byName: 'Ewa Inna', at: DateTime(2026, 11, 29, 14, 4, 30));
      controllable.revokeGate!.complete();
      await tester.pumpAndSettle();

      expect((await controllable.get(id))!.revokeReason, '');
      expect(find.byKey(const ValueKey('revoke-by-other')), findsOneWidget);
      expect(find.textContaining('Twoje odwołanie (podpis i powód) nie zostało zapisane'), findsOneWidget);
    });

    testWidgets('limit czasu, ale odwołanie doszło: gdy strumień pokaże „Odwołany", błąd znika sam', (tester) async {
      final day = StreamController<SpecialOrdersSnapshot>();
      addTearDown(day.close);
      final controllable = ControllableOrderService(firestore)
        ..revokeErrors.add(TimeoutException('x'))
        ..revokeWritesBeforeFailing = true;
      final id = await controllable.issue(testOrder());
      final issued = (await controllable.get(id))!;
      controllable.dayStream = (date, call) => day.stream;
      await _pumpDetail(tester, service: controllable, orderId: id, initialOrder: issued);
      day.add(serverSnapshot([issued]));
      await tester.pumpAndSettle();

      await openRevokeDialog(tester);
      await tester.tap(find.byKey(const ValueKey('revoke-confirm')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('revoke-unknown')), findsOneWidget);

      day.add(serverSnapshot([(await controllable.get(id))!]));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('revoke-unknown')), findsNothing);
      expect(find.textContaining('Nie wiadomo'), findsNothing);
      expect(find.text('Odwołany'), findsOneWidget);
      expect(controllable.revokeCalls, 1);
    });

    testWidgets('okno odwołania: miejsce, pociąg, adresat, wydający; ostrzeżenie przy potwierdzonym', (tester) async {
      final id = await service.issue(testOrder(place: SpecialOrderPlace.m2, trainLabel: '3/7'));
      await service.acknowledge(id, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 14, 4, 30));
      await _pumpDetail(tester, service: service, orderId: id, initialOrder: (await service.get(id))!);
      await openRevokeDialog(tester);

      final dialog = find.byType(AlertDialog);
      expect(find.descendant(of: dialog, matching: find.text('Odwołać rozkaz S nr 7 (M2, poc. 3/7)?')), findsOneWidget);
      for (final text in ['Miejsce: M2', 'Pociąg: 3/7', 'Adresat: Jan Kowalski', 'Wydał: Anna Nowak, godz. 14:04']) {
        expect(find.descendant(of: dialog, matching: find.text(text, findRichText: true)), findsOneWidget, reason: text);
      }
      expect(find.byKey(const ValueKey('revoke-warn-acknowledged')), findsOneWidget);
      expect(find.textContaining('już potwierdził ten rozkaz (godz. 14:04)'), findsOneWidget);
      // Własny rozkaz — bez ostrzeżenia o cudzym.
      expect(find.byKey(const ValueKey('revoke-warn-other-issuer')), findsNothing);
    });
  });
}
