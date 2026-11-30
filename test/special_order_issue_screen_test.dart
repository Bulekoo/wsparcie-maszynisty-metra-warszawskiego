import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/shift.dart';
import 'package:maszynista_metra/models/special_order.dart';
import 'package:maszynista_metra/models/special_order_template.dart';
import 'package:maszynista_metra/models/staff_position.dart';
import 'package:maszynista_metra/screens/special_order_issue_screen.dart';
import 'package:maszynista_metra/screens/special_orders_board_screen.dart';
import 'package:maszynista_metra/services/auth_service.dart';
import 'package:maszynista_metra/services/special_order_sync_service.dart';
import 'package:maszynista_metra/widgets/special_order_document.dart';
import 'package:maszynista_metra/widgets/special_order_form/active_shift_picker.dart';
import 'package:maszynista_metra/widgets/special_order_form/day_orders_watch.dart';
import 'package:maszynista_metra/widgets/special_order_form/order_clause_editor.dart';

import 'special_order_issuing_support.dart';

const _number = ValueKey('order-number');
const _train = ValueKey('order-train');
const _station = ValueKey('order-station');
const _submit = ValueKey('issue-submit');
const _confirm = ValueKey('issue-confirm');

List<Shift> _activeShifts() => [
      testShift('sh-kowalski', uid: 'masz1', driver: 'Jan Kowalski', obieg: '5', train: '23'),
      testShift('sh-zielinski', uid: 'masz2', driver: 'Ewa Zielińska', obieg: '8', train: '31'),
      testShift('sh-m2', uid: 'masz3', driver: 'Adam Wójcik', line: 'M2', obieg: '3', train: '7'),
      // Instruktor pełniący funkcję — aktywna służba bez pociągu.
      testShift('sh-instr', uid: 'instr1', driver: 'Instruktor Bez Pociągu', role: StaffPosition.instruktor),
    ];

Future<void> _pumpIssue(
  WidgetTester tester, {
  required SpecialOrderSyncService service,
  required FakeShiftRepository shifts,
  AppUser? issuer,
  SpecialOrder? copyFrom,
  DateTime Function()? now,
  FakeRosterSource? rosters,
  SpecialOrderPlace? initialPlace,
  // Miejsca nie ma z automatu — wydający wybiera je sam, jak w aplikacji.
  SpecialOrderPlace? choosePlace = SpecialOrderPlace.m1,
}) async {
  useTallScreen(tester);
  final roster = rosters ?? FakeRosterSource();
  addTearDown(roster.close);
  await tester.pumpWidget(
    MaterialApp(
      home: SpecialOrderIssueScreen(
        service: service,
        shiftRepository: shifts,
        issuer: issuer ?? testDispatcher(),
        now: now ?? () => kTestNow,
        copyFrom: copyFrom,
        initialPlace: initialPlace,
        rosterWatch: roster.watch,
      ),
    ),
  );
  await tester.pumpAndSettle();
  if (choosePlace != null) {
    await tester.tap(find.byKey(ValueKey('order-place-${choosePlace.code}')));
    await tester.pumpAndSettle();
  }
}

Future<void> _pickShift(WidgetTester tester, String shiftId) async {
  await tester.tap(find.byKey(activeShiftTileKey(shiftId)));
  await tester.pumpAndSettle();
}

Future<void> _check(WidgetTester tester, String clauseId) async {
  await tester.tap(find.byKey(orderClauseKey(clauseId)));
  await tester.pumpAndSettle();
}

Future<void> _fill(WidgetTester tester, Key key, String text) async {
  await tester.enterText(find.byKey(key), text);
  await tester.pumpAndSettle();
}

Future<void> _submitAndConfirm(WidgetTester tester) async {
  await tester.tap(find.byKey(_submit));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(_confirm));
  await tester.pumpAndSettle();
}

/// Linie dokumentu pokazanego w podglądzie — to, co zobaczy maszynista.
List<String> _previewLines(WidgetTester tester) =>
    specialOrderLines(tester.widget<SpecialOrderDocument>(find.byKey(const ValueKey('order-preview'))).order);

String _fieldText(WidgetTester tester, Key key) =>
    tester.widget<EditableText>(find.descendant(of: find.byKey(key), matching: find.byType(EditableText))).controller.text;

bool _fieldEnabled(WidgetTester tester, Key key) => tester.widget<TextField>(find.byKey(key)).enabled ?? true;

void main() {
  late FakeFirebaseFirestore firestore;
  late SpecialOrderSyncService service;
  late FakeShiftRepository shifts;

  setUp(() {
    firestore = FakeFirebaseFirestore();
    service = SpecialOrderSyncService(firestore: firestore);
    shifts = FakeShiftRepository(_activeShifts());
  });

  group('składanie i wydanie rozkazu', () {
    testWidgets('rozkaz S z kilkoma punktami trafia do bazy dokładnie w brzmieniu z podglądu', (tester) async {
      // Dziś wydano już S nr 6 na M1 — podpowiedź numeru to 7.
      await service.issue(testOrder(number: '6', recipientUid: 'ktos', issuedAt: DateTime(2026, 11, 29, 9, 0)));
      await _pumpIssue(tester, service: service, shifts: shifts);

      expect(_fieldText(tester, _number), '7');
      expect(find.text('29.11.2026'), findsOneWidget);

      await _pickShift(tester, 'sh-kowalski');
      await _fill(tester, _station, 'a7');
      await _check(tester, 's3b');
      await _fill(tester, orderFieldKey('s3b', 'stacja'), 'a11');
      await _check(tester, 's1a');
      await _fill(tester, orderFieldKey('s1a', 'semafor'), 'ky22');
      await _check(tester, 's1c');
      await _fill(tester, orderFieldKey('s1c', 'tor'), '2');
      await _fill(tester, const ValueKey('order-relayed-name'), 'Wiśniewski');
      await _fill(tester, const ValueKey('order-relayed-time'), '14:06');

      // Oznaczenia widać wielkimi literami już w polu.
      expect(_fieldText(tester, orderFieldKey('s1a', 'semafor')), 'KY22');

      const expected = [
        'ROZKAZ SZCZEGÓLNY „S" nr 7',
        'M1, stacja A7',
        'dla pociągu 5/23, dnia 29.11.2026',
        '',
        '1. Zezwalam:',
        '  • przejechać obok wskazującego sygnał „STÓJ" (wątpliwy) semafora KY22',
        '  • wyjechać z toru stacyjnego nr 2 nie posiadającego semafora',
        '3. Nakazuję:',
        '  • zatrzymać się przy peronie stacji metra A11',
        '',
        'Wydał: Anna Nowak, godz. 14:05',
        'Przekazał: Wiśniewski, godz. 14:06',
        'Otrzymał: Jan Kowalski — czeka na potwierdzenie',
      ];
      expect(_previewLines(tester), expected);

      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();
      // Podsumowanie przed wydaniem: rodzaj, numer, pociąg, adresat.
      final dialog = find.byType(AlertDialog);
      expect(find.descendant(of: dialog, matching: find.textContaining('Rozkaz szczególny „S"', findRichText: true)),
          findsOneWidget);
      expect(find.descendant(of: dialog, matching: find.textContaining('Numer: 7', findRichText: true)), findsOneWidget);
      expect(find.descendant(of: dialog, matching: find.textContaining('Pociąg: 5/23', findRichText: true)),
          findsOneWidget);
      expect(find.descendant(of: dialog, matching: find.textContaining('Adresat: Jan Kowalski', findRichText: true)),
          findsOneWidget);
      // Samo otwarcie podsumowania niczego jeszcze nie wydaje.
      expect(await storedOrders(firestore), hasLength(1));

      await tester.tap(find.byKey(_confirm));
      await tester.pumpAndSettle();

      final stored = (await storedOrders(firestore)).last;
      expect(specialOrderLines(stored), expected);
      expect(stored.kind, SpecialOrderKind.s);
      expect(stored.place, SpecialOrderPlace.m1);
      expect(stored.issuedByUid, 'dysp1');
      expect(stored.issuedAt, kTestNow);
      expect(stored.recipientUid, 'masz1');
      expect(stored.orderDate, kTestToday);
      expect(stored.status, SpecialOrderStatus.issued);
      expect(stored.templateVersion, kSpecialOrderTemplateS.version);
      // Reguły odrzucają rozkaz, który już przy wydaniu ma pola potwierdzenia
      // albo odwołania.
      final raw = (await firestore.collection('special_orders').doc(stored.id).get()).data()!;
      expect(raw.keys, isNot(contains('acknowledgedAt')));
      expect(raw.keys, isNot(contains('acknowledgedByName')));
      expect(raw.keys, isNot(contains('revokedAt')));

      // Po wydaniu: szczegóły rozkazu z „Czeka na potwierdzenie", nie formularz.
      expect(find.byType(SpecialOrderIssueScreen), findsNothing);
      expect(find.byType(SpecialOrderDetailScreen), findsOneWidget);
      expect(find.text('Czeka na potwierdzenie'), findsOneWidget);
      expect(specialOrderLines(tester.widget<SpecialOrderDocument>(find.byType(SpecialOrderDocument)).order), expected);
    });

    testWidgets('rozkaz O z tabelą: wiersze dodawane i usuwane, każdy w osobnej linii dokumentu', (tester) async {
      await _pumpIssue(tester, service: service, shifts: shifts);

      await tester.tap(find.byKey(const ValueKey('order-kind-O')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('order-place-M2')));
      await tester.pumpAndSettle();
      // Punkty rozkazu S znikły, są punkty O — wprost ze wzoru.
      expect(find.byKey(orderClauseKey('s1a')), findsNothing);
      for (final clause in kSpecialOrderTemplateO.allClauses) {
        expect(find.byKey(orderClauseKey(clause.id)), findsOneWidget, reason: clause.id);
      }

      await _pickShift(tester, 'sh-m2');
      await _check(tester, 'o1f');
      // Zaznaczenie punktu z tabelą od razu daje pierwszy wiersz (id 0).
      Future<void> fillRow(int rowId, Map<String, String> values) async {
        for (final e in values.entries) {
          await _fill(tester, orderCellKey('o1f', rowId, e.key), e.value);
        }
      }

      await fillRow(0, {'miejsce': 'do usunięcia', 'od': '1', 'do': '2', 'predkosc': '10', 'powod': 'x'});
      await tester.tap(find.byKey(orderAddRowKey('o1f')));
      await tester.pumpAndSettle();
      await fillRow(1, {'miejsce': 'na szlaku C9–C10', 'od': '5,1', 'do': '5,4', 'predkosc': '30', 'powod': 'pęknięta szyna'});
      await tester.tap(find.byKey(orderAddRowKey('o1f')));
      await tester.pumpAndSettle();
      await fillRow(2, {'miejsce': 'na stacji metra C11', 'od': '8,0', 'do': '8,1', 'predkosc': '15', 'powod': 'prace'});
      // Usunięcie pierwszego wiersza nie przestawia wartości pozostałych.
      await tester.tap(find.byKey(orderRemoveRowKey('o1f', 0)));
      await tester.pumpAndSettle();
      expect(_fieldText(tester, orderCellKey('o1f', 1, 'miejsce')), 'na szlaku C9–C10');

      await _check(tester, 'o3a');
      await _fill(tester, orderFieldKey('o3a', 'pociag'), '12');
      await _fill(tester, orderFieldKey('o3a', 'stacja'), 'c9');

      await _submitAndConfirm(tester);

      final stored = (await storedOrders(firestore)).single;
      expect(specialOrderLines(stored), [
        'ROZKAZ SZCZEGÓLNY „O" nr 1',
        'M2',
        'dla pociągu 3/7, dnia 29.11.2026',
        '',
        '1. Nakazuję:',
        '  • zmniejszyć szybkość jazdy:',
        '    — na szlaku C9–C10 od km 5,1 do km 5,4 do 30 km/h z powodu: pęknięta szyna',
        '    — na stacji metra C11 od km 8,0 do km 8,1 do 15 km/h z powodu: prace',
        '3.',
        '  • Nie otrzymałem potwierdzenia przyjazdu poc. 12 do stacji C9 jechać na widoczność.',
        '',
        'Wydał: Anna Nowak, godz. 14:05',
        'Otrzymał: Adam Wójcik — czeka na potwierdzenie',
      ]);
      expect(stored.kind, SpecialOrderKind.o);
      expect(stored.place, SpecialOrderPlace.m2);
      expect(stored.recipientUid, 'masz3');
      expect(stored.clauses.first.rows, [
        {'miejsce': 'na szlaku C9–C10', 'od': '5,1', 'do': '5,4', 'predkosc': '30', 'powod': 'pęknięta szyna'},
        {'miejsce': 'na stacji metra C11', 'od': '8,0', 'do': '8,1', 'predkosc': '15', 'powod': 'prace'},
      ]);
      expect(stored.relayedByName, '');
    });

    testWidgets('formularz pokazuje wszystkie działy i punkty wzoru S w jego kolejności', (tester) async {
      await _pumpIssue(tester, service: service, shifts: shifts);
      double? previous;
      for (final section in kSpecialOrderTemplateS.sections) {
        expect(find.text(section.title), findsOneWidget, reason: section.title);
        for (final clause in section.clauses) {
          final y = tester.getTopLeft(find.byKey(orderClauseKey(clause.id))).dy;
          if (previous != null) expect(y, greaterThan(previous), reason: clause.id);
          previous = y;
        }
      }
      // Pola pojawiają się dopiero po zaznaczeniu punktu.
      expect(find.byKey(orderFieldKey('s1a', 'semafor')), findsNothing);
      await _check(tester, 's1a');
      expect(find.byKey(orderFieldKey('s1a', 'semafor')), findsOneWidget);
    });
  });

  group('walidacja', () {
    testWidgets('pusty formularz: nic nie zostaje wydane, braki wypisane zbiorczo i przy polach', (tester) async {
      await _pumpIssue(tester, service: service, shifts: shifts);
      await _fill(tester, _number, '');

      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(await storedOrders(firestore), isEmpty);
      expect(find.text('Rozkazu nie można jeszcze wydać:'), findsOneWidget);
      expect(find.text('• Brak numeru rozkazu.'), findsOneWidget);
      expect(find.text('• Nie wybrano adresata (pociągu z listy aktywnych służb).'), findsOneWidget);
      expect(find.text('• Brak oznaczenia pociągu („dla pociągu …").'), findsOneWidget);
      expect(find.text('• Nie zaznaczono żadnego punktu rozkazu.'), findsOneWidget);
      // Przy polach.
      expect(find.text('Wpisz numer rozkazu'), findsOneWidget);
      expect(find.text('Wpisz oznaczenie pociągu (obieg/pociąg)'), findsOneWidget);
      expect(find.text('Zaznacz co najmniej jeden punkt rozkazu'), findsOneWidget);
      expect(find.text('Wybierz pociąg z listy aktywnych służb — rozkaz musi mieć adresata'), findsOneWidget);
    });

    testWidgets('zaznaczony punkt z pustym polem blokuje wydanie; po uzupełnieniu rozkaz przechodzi', (tester) async {
      await _pumpIssue(tester, service: service, shifts: shifts);
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's3a');
      await _fill(tester, orderFieldKey('s3a', 'semafor'), 'ky22');

      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(await storedOrders(firestore), isEmpty);
      expect(find.text('Brakuje: Stacja'), findsOneWidget);
      expect(find.textContaining('brakuje: Stacja.'), findsOneWidget);
      expect(find.text('Uzupełnij'), findsOneWidget);

      await _fill(tester, orderFieldKey('s3a', 'stacja'), 'a1');
      expect(find.text('Rozkazu nie można jeszcze wydać:'), findsNothing);
      await _submitAndConfirm(tester);

      final stored = (await storedOrders(firestore)).single;
      expect(stored.clauses.single.text, 'zatrzymać się przed następnym w kierunku jazdy semaforem KY22 na stacji A1');
    });

    testWidgets('pusta tabela i niepełny wiersz blokują wydanie', (tester) async {
      await _pumpIssue(tester, service: service, shifts: shifts);
      await tester.tap(find.byKey(const ValueKey('order-kind-O')));
      await tester.pumpAndSettle();
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 'o1f');
      await _fill(tester, orderCellKey('o1f', 0, 'miejsce'), 'na szlaku A7–A8');

      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.textContaining('Do km/h (wiersz 1)'), findsWidgets);

      await tester.tap(find.byKey(orderRemoveRowKey('o1f', 0)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Brakuje: co najmniej jeden wiersz tabeli'), findsOneWidget);
      expect(await storedOrders(firestore), isEmpty);
    });

    testWidgets('numer zajęty dziś przez taki sam rodzaj i miejsce — ostrzeżenie przy polu i w podsumowaniu', (
      tester,
    ) async {
      await service.issue(testOrder(number: '6', recipientUid: 'ktos'));
      await _pumpIssue(tester, service: service, shifts: shifts);
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');
      await _fill(tester, _number, '6');

      expect(find.text('Numer 6 jest już dziś użyty dla rozkazu S (M1).'), findsOneWidget);
      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: find.byType(AlertDialog), matching: find.textContaining('Numer 6 jest już dziś użyty')),
        findsOneWidget,
      );
      // Ostrzeżenie nie blokuje — numerację prowadzi wydający.
      await tester.tap(find.byKey(_confirm));
      await tester.pumpAndSettle();
      expect((await storedOrders(firestore)).map((o) => o.number), ['6', '6']);
    });
  });

  group('numer rozkazu', () {
    testWidgets('podpowiedź idzie za listą dnia, rodzajem i miejscem — dopóki wydający nie wpisze własnego', (
      tester,
    ) async {
      await service.issue(testOrder(number: '6', recipientUid: 'ktos'));
      await service.issue(testOrder(kind: SpecialOrderKind.o, number: '40', recipientUid: 'ktos'));
      await _pumpIssue(tester, service: service, shifts: shifts);
      expect(_fieldText(tester, _number), '7');

      // Inny dyspozytor wydał w międzyczasie S nr 7 — podpowiedź przeskakuje.
      await service.issue(testOrder(number: '7', recipientUid: 'ktos', issuedByUid: 'dysp2'));
      await tester.pumpAndSettle();
      expect(_fieldText(tester, _number), '8');

      await tester.tap(find.byKey(const ValueKey('order-kind-O')));
      await tester.pumpAndSettle();
      expect(_fieldText(tester, _number), '41');
      await tester.tap(find.byKey(const ValueKey('order-place-M2')));
      await tester.pumpAndSettle();
      expect(_fieldText(tester, _number), '1');

      // Numer wpisany ręcznie zostaje, cokolwiek się potem zmieni.
      await _fill(tester, _number, '15a');
      await tester.tap(find.byKey(const ValueKey('order-kind-S')));
      await tester.pumpAndSettle();
      await service.issue(testOrder(number: '9', place: SpecialOrderPlace.m2, recipientUid: 'ktos'));
      await tester.pumpAndSettle();
      expect(_fieldText(tester, _number), '15a');
    });

    testWidgets('lista dnia się nie wczytała: brak podpowiedzi (nie „1" na ślepo) i wyjaśnienie', (tester) async {
      final failing = StreamController<SpecialOrdersSnapshot>();
      addTearDown(failing.close);
      final scripted = ScriptedStreamService(firestore, [failing.stream]);
      await _pumpIssue(tester, service: scripted, shifts: shifts);
      expect(_fieldText(tester, _number), '');
      expect(find.textContaining('Wczytuję dzisiejsze rozkazy'), findsOneWidget);

      failing.addError(firestoreError('unavailable'));
      await tester.pumpAndSettle();
      expect(_fieldText(tester, _number), '');
      expect(find.textContaining('brak podpowiedzi, wpisz numer z książki rozkazów'), findsOneWidget);
      // Błąd strumienia ma „Ponów" — nowy nasłuch (tu już prawdziwy).
      expect(find.byKey(const ValueKey('day-orders-retry')), findsOneWidget);

      // Numer wpisany ręcznie wystarcza do wydania.
      await _fill(tester, _number, '12');
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');
      await _submitAndConfirm(tester);
      expect((await storedOrders(firestore)).single.number, '12');
    });
  });

  group('układ', () {
    testWidgets('szeroki ekran: podgląd obok formularza, wydanie działa tak samo', (tester) async {
      await _pumpIssue(tester, service: service, shifts: shifts);
      useTallScreen(tester, width: 1400);
      await tester.pumpAndSettle();

      final previewX = tester.getTopLeft(find.byKey(const ValueKey('order-preview'))).dx;
      final formX = tester.getTopLeft(find.byKey(_number)).dx;
      expect(previewX, greaterThan(formX + 400));

      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's2b');
      await _fill(tester, orderFieldKey('s2b', 'stacja'), 'a7');
      expect(_previewLines(tester), contains('  • na stację metra A7'));
      await _submitAndConfirm(tester);
      expect((await storedOrders(firestore)).single.clauses.single.text, 'na stację metra A7');
    });

    testWidgets('wąski ekran: formularz O ze wszystkimi punktami i tabelą mieści się bez przepełnień', (tester) async {
      await _pumpIssue(tester, service: service, shifts: shifts);
      // 480, nie 360: nagłówek wspólnego SpecialOrderDocument (jądro) trzyma
      // etykietę stanu w jednej linii, a czcionka testowa ma znaki szerokie
      // na 1 em — przy 360 px przepełniałby się sam podgląd, nie formularz.
      useTallScreen(tester, width: 480, height: 12000);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('order-kind-O')));
      await tester.pumpAndSettle();
      for (final clause in kSpecialOrderTemplateO.allClauses) {
        await _check(tester, clause.id);
      }
      await _pickShift(tester, 'sh-kowalski');
      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();
      // Przepełnienie układu zgłosiłoby wyjątek i wywróciło test.
      expect(tester.takeException(), isNull);
      expect(find.text('Rozkazu nie można jeszcze wydać:'), findsOneWidget);
    });
  });

  group('pociąg i adresat', () {
    testWidgets('lista: tylko jeżdżące służby z wybranej linii; wybór ustawia adresata i podpowiada pociąg', (
      tester,
    ) async {
      await _pumpIssue(tester, service: service, shifts: shifts);

      expect(find.byKey(activeShiftTileKey('sh-kowalski')), findsOneWidget);
      expect(find.byKey(activeShiftTileKey('sh-zielinski')), findsOneWidget);
      expect(find.byKey(activeShiftTileKey('sh-m2')), findsNothing);
      expect(find.byKey(activeShiftTileKey('sh-instr')), findsNothing);
      // Obieg/pociąg, nazwisko (osobno, wyraźnie), od kiedy służba.
      expect(find.text('5/23'), findsOneWidget);
      expect(find.descendant(of: find.byKey(activeShiftTileKey('sh-kowalski')), matching: find.text('Jan Kowalski')),
          findsOneWidget);
      expect(find.descendant(of: find.byKey(activeShiftTileKey('sh-kowalski')), matching: find.text('M1 · służba od 05:40')),
          findsOneWidget);

      await _pickShift(tester, 'sh-zielinski');

      expect(_fieldText(tester, _train), '8/31');
      expect(_previewLines(tester), contains('dla pociągu 8/31, dnia 29.11.2026'));
      expect(_previewLines(tester).last, 'Otrzymał: Ewa Zielińska — czeka na potwierdzenie');
      // Po wyborze lista się zwija do adresata.
      expect(find.byKey(activeShiftTileKey('sh-kowalski')), findsNothing);
      expect(find.text('Adresat'), findsOneWidget);

      // Pociąg jest tylko podpowiedzią — można poprawić, adresat zostaje.
      await _fill(tester, _train, '8/33');
      await _check(tester, 's1b');
      await _submitAndConfirm(tester);
      final stored = (await storedOrders(firestore)).single;
      expect(stored.trainLabel, '8/33');
      expect(stored.recipientUid, 'masz2');
      expect(stored.recipientName, 'Ewa Zielińska');
    });

    testWidgets('zmiana linii zdejmuje adresata, którego na niej nie ma', (tester) async {
      await _pumpIssue(tester, service: service, shifts: shifts);
      await _pickShift(tester, 'sh-kowalski');

      await tester.tap(find.byKey(const ValueKey('order-place-M2')));
      await tester.pumpAndSettle();

      expect(find.text('Adresat'), findsNothing);
      expect(find.byKey(activeShiftTileKey('sh-m2')), findsOneWidget);
      expect(_previewLines(tester).last, 'Otrzymał: … — czeka na potwierdzenie');

      // STP nie zawęża do linii.
      await tester.tap(find.byKey(const ValueKey('order-place-STP')));
      await tester.pumpAndSettle();
      expect(find.byKey(activeShiftTileKey('sh-kowalski')), findsOneWidget);
      expect(find.byKey(activeShiftTileKey('sh-m2')), findsOneWidget);
    });

    testWidgets('lista służb się nie wczytała: jasny komunikat, ponowienie, a bez adresata wydać się nie da', (
      tester,
    ) async {
      shifts.fail = true;
      await _pumpIssue(tester, service: service, shifts: shifts);

      expect(find.textContaining('Nie udało się wczytać aktywnych służb'), findsOneWidget);
      expect(find.byKey(activeShiftTileKey('sh-kowalski')), findsNothing);

      // Nawet z kompletną treścią i ręcznie wpisanym pociągiem — bez adresata nic.
      await _check(tester, 's1b');
      await _fill(tester, _train, '5/23');
      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(await storedOrders(firestore), isEmpty);
      expect(find.text('• Nie wybrano adresata (pociągu z listy aktywnych służb).'), findsOneWidget);

      shifts.fail = false;
      await tester.tap(find.text('Ponów'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Nie udało się wczytać aktywnych służb'), findsNothing);
      expect(find.byKey(activeShiftTileKey('sh-kowalski')), findsOneWidget);
    });

    testWidgets('brak aktywnych służb na linii: komunikat i odświeżenie, nie pusta lista', (tester) async {
      shifts.shifts = [testShift('sh-m2', uid: 'masz3', driver: 'Adam Wójcik', line: 'M2', obieg: '3', train: '7')];
      await _pumpIssue(tester, service: service, shifts: shifts);

      expect(find.textContaining('Brak aktywnych służb maszynistów na linii M1'), findsOneWidget);

      shifts.shifts = _activeShifts();
      await tester.tap(find.text('Odśwież'));
      await tester.pumpAndSettle();
      expect(find.byKey(activeShiftTileKey('sh-kowalski')), findsOneWidget);
    });

    testWidgets('adresat skończył służbę w trakcie wypełniania: rozkaz nie zostaje wydany', (tester) async {
      await _pumpIssue(tester, service: service, shifts: shifts);
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');

      shifts.shifts = [_activeShifts()[1]];
      await _submitAndConfirm(tester);

      expect(await storedOrders(firestore), isEmpty);
      expect(find.byType(SpecialOrderIssueScreen), findsOneWidget);
      expect(find.textContaining('Rozkaz NIE został wydany: Jan Kowalski zakończył służbę'), findsOneWidget);
      // Adresat zdjęty, lista odświeżona.
      expect(find.text('Adresat'), findsNothing);
      expect(find.byKey(activeShiftTileKey('sh-zielinski')), findsOneWidget);
      expect(find.byKey(activeShiftTileKey('sh-kowalski')), findsNothing);
    });

    testWidgets('nie da się sprawdzić służby tuż przed wydaniem: rozkaz nie idzie na ślepo', (tester) async {
      await _pumpIssue(tester, service: service, shifts: shifts);
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');

      shifts.fail = true;
      await _submitAndConfirm(tester);

      expect(await storedOrders(firestore), isEmpty);
      expect(find.textContaining('nie udało się sprawdzić z serwerem, czy służba adresata nadal trwa'), findsOneWidget);
    });
  });

  group('zapis: stan w toku, błąd, ponowienie', () {
    Future<void> prepare(WidgetTester tester, ControllableOrderService controllable) async {
      await _pumpIssue(tester, service: controllable, shifts: shifts);
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');
    }

    testWidgets('w trakcie zapisu przycisk pokazuje „Wydaję rozkaz…" i nie da się wydać drugi raz', (tester) async {
      final controllable = ControllableOrderService(firestore)..issueGate = Completer<void>();
      await prepare(tester, controllable);

      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_confirm));
      // Bez pumpAndSettle: kółko postępu kręci się, dopóki zapis trwa.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Wydaję rozkaz…'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(_submit)).onPressed, isNull);
      expect(find.byType(SpecialOrderDetailScreen), findsNothing);
      expect(await storedOrders(firestore), isEmpty);

      controllable.issueGate!.complete();
      await tester.pumpAndSettle();
      expect(controllable.issueCalls, 1);
      expect(find.byType(SpecialOrderDetailScreen), findsOneWidget);
      expect(await storedOrders(firestore), hasLength(1));
    });

    testWidgets('błąd zapisu: widoczny komunikat, formularz zostaje, „Ponów" wydaje rozkaz', (tester) async {
      final controllable = ControllableOrderService(firestore)..issueErrors.add(firestoreError('unavailable'));
      await prepare(tester, controllable);

      await _submitAndConfirm(tester);

      expect(find.text('Rozkaz NIE został wydany. Brak sieci — spróbuj ponownie.'), findsOneWidget);
      expect(find.byType(SpecialOrderIssueScreen), findsOneWidget);
      expect(find.byType(SpecialOrderDetailScreen), findsNothing);
      expect(await storedOrders(firestore), isEmpty);
      // Treść nie przepadła.
      expect(_previewLines(tester), contains('1. Zezwalam:'));

      await tester.tap(find.text('Ponów'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_confirm));
      await tester.pumpAndSettle();

      expect(controllable.issueCalls, 2);
      expect(await storedOrders(firestore), hasLength(1));
      expect(find.byType(SpecialOrderDetailScreen), findsOneWidget);
    });

    testWidgets('pewny błąd: ta sama treść ponawiana pod tym samym id, zmieniona treść dostaje nowe id', (tester) async {
      final controllable = ControllableOrderService(firestore)
        ..issueErrors.addAll([firestoreError('unavailable'), firestoreError('permission-denied')]);
      await prepare(tester, controllable);

      await _submitAndConfirm(tester);
      await tester.tap(find.text('Ponów'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_confirm));
      await tester.pumpAndSettle();
      expect(find.text('Rozkaz NIE został wydany. Brak uprawnień do tej operacji na rozkazie.'), findsOneWidget);
      // Po pewnym błędzie edycja jest dozwolona.
      expect(_fieldEnabled(tester, _train), isTrue);
      await _fill(tester, _train, '5/24');
      await tester.tap(find.text('Ponów'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_confirm));
      await tester.pumpAndSettle();

      final ids = controllable.issueIds;
      expect(ids, hasLength(3));
      expect(ids.every((id) => id != null && id.isNotEmpty), isTrue);
      expect(ids[1], ids[0]);
      expect(ids[2], isNot(ids[0]));
      final stored = (await storedOrders(firestore)).single;
      expect(stored.id, ids[2]);
      expect(stored.trainLabel, '5/24');
    });
  });

  group('wynik nieznany (przekroczony limit czasu)', () {
    Future<ControllableOrderService> prepare(
      WidgetTester tester, {
      Object? error,
      bool writes = false,
      StreamController<SpecialOrdersSnapshot>? day,
    }) async {
      final controllable = ControllableOrderService(firestore)
        ..issueErrors.add(error ?? TimeoutException('brak odpowiedzi'))
        ..issueWritesBeforeFailing = writes;
      if (day != null) controllable.dayStream = (date, call) => call == 0 ? day.stream : null;
      await _pumpIssue(tester, service: controllable, shifts: shifts);
      day?.add(serverSnapshot(const []));
      await tester.pumpAndSettle();
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');
      await _submitAndConfirm(tester);
      return controllable;
    }

    void expectUnknownAndLocked(WidgetTester tester) {
      expect(find.text('Nie wiadomo, czy rozkaz został wydany'), findsOneWidget);
      // Nigdy „NIE został wydany", skoro tego nie wiadomo.
      expect(find.textContaining('NIE został wydany'), findsNothing);
      expect(find.text('Sprawdź i ponów'), findsOneWidget);
      // Treść, adresat i numer zablokowane.
      expect(_fieldEnabled(tester, _number), isFalse);
      expect(_fieldEnabled(tester, _train), isFalse);
      expect(tester.widget<FilledButton>(find.byKey(_submit)).onPressed, isNull);
      expect(find.text('Zmień pociąg'), findsOneWidget);
      expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'Zmień pociąg')).onPressed, isNull);
    }

    testWidgets('zapis nie doszedł: „Sprawdź i ponów" czyta serwer, nie ma — wydaje pod TYM SAMYM id', (tester) async {
      final controllable = await prepare(tester);
      expectUnknownAndLocked(tester);
      expect(await storedOrders(firestore), isEmpty);

      // Zmiana rodzaju też zablokowana — treść musi zostać ta sama.
      await tester.tap(find.byKey(const ValueKey('order-kind-O')));
      await tester.pumpAndSettle();
      expect(find.byKey(orderClauseKey('s1b')), findsOneWidget);

      await tester.tap(find.text('Sprawdź i ponów'));
      await tester.pumpAndSettle();

      // Sprawdzenie z serwera, a po wydaniu — odczyt wydanego rozkazu ze
      // stanu serwera (ponowienie mogło trafić na pierwotny dokument).
      expect(controllable.getFromServer, [true, true]);
      expect(controllable.issueCalls, 2);
      expect(controllable.issueIds[1], controllable.issueIds[0]);
      final stored = (await storedOrders(firestore)).single;
      expect(stored.id, controllable.issueIds[0]);
      expect(find.byType(SpecialOrderDetailScreen), findsOneWidget);
    });

    testWidgets('zapis doszedł: „Sprawdź i ponów" znajduje go na serwerze i przechodzi do szczegółów bez drugiego zapisu', (
      tester,
    ) async {
      // Nasłuch dnia milczy po pierwszej liście — o wyniku mówi dopiero odczyt.
      final day = StreamController<SpecialOrdersSnapshot>();
      addTearDown(day.close);
      final controllable = await prepare(tester, writes: true, day: day);
      expectUnknownAndLocked(tester);
      expect(await storedOrders(firestore), hasLength(1));

      await tester.tap(find.text('Sprawdź i ponów'));
      await tester.pumpAndSettle();

      expect(controllable.getFromServer, [true]);
      expect(controllable.issueCalls, 1);
      expect(await storedOrders(firestore), hasLength(1));
      expect(find.byType(SpecialOrderDetailScreen), findsOneWidget);
      expect(find.text('Rozkaz S nr 1 (M1, poc. 5/23) został wydany — serwer go ma.'), findsOneWidget);
    });

    testWidgets('nie da się sprawdzić: dalej „nie wiadomo", a po udanym sprawdzeniu wydanie pod tym samym id', (
      tester,
    ) async {
      final controllable = await prepare(tester, error: firestoreError('deadline-exceeded'));
      controllable.getErrors.add(firestoreError('unavailable'));

      await tester.tap(find.text('Sprawdź i ponów'));
      await tester.pumpAndSettle();
      expectUnknownAndLocked(tester);
      expect(find.textContaining('Nie udało się sprawdzić na serwerze'), findsOneWidget);
      expect(controllable.issueCalls, 1);

      await tester.tap(find.text('Sprawdź i ponów'));
      await tester.pumpAndSettle();
      expect(controllable.issueCalls, 2);
      expect(controllable.issueIds.toSet(), hasLength(1));
      expect(await storedOrders(firestore), hasLength(1));
      expect(find.byType(SpecialOrderDetailScreen), findsOneWidget);
    });

    testWidgets('rozkaz o tym id pojawia się w stanie serwera: błąd sam zmienia się w „jednak wydany"', (tester) async {
      final day = StreamController<SpecialOrdersSnapshot>();
      addTearDown(day.close);
      final controllable = await prepare(tester, writes: true, day: day);
      expectUnknownAndLocked(tester);
      final stored = (await storedOrders(firestore)).single;

      // Lista z pamięci urządzenia NIE jest dowodem wydania.
      day.add(cacheSnapshot([stored]));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expectUnknownAndLocked(tester);

      day.add(serverSnapshot([stored]));
      await tester.pumpAndSettle();
      expect(find.text('Rozkaz jednak został wydany'), findsOneWidget);
      expect(find.text('Nie wiadomo, czy rozkaz został wydany'), findsNothing);
      expect(find.textContaining('NIE został wydany'), findsNothing);
      expect(tester.widget<FilledButton>(find.byKey(_submit)).onPressed, isNull);
      // Własny rozkaz nie jest „zajętym numerem".
      expect(find.textContaining('jest już dziś użyty'), findsNothing);

      await tester.tap(find.text('Pokaż wydany rozkaz'));
      await tester.pumpAndSettle();
      expect(controllable.issueCalls, 1);
      expect(find.byType(SpecialOrderDetailScreen), findsOneWidget);
    });

    testWidgets('wyjście przy nieznanym wyniku ostrzega, że rozkaz mógł zostać wydany', (tester) async {
      final controllable = ControllableOrderService(firestore)..issueErrors.add(TimeoutException('x'));
      final rosters = FakeRosterSource();
      addTearDown(rosters.close);
      useTallScreen(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => SpecialOrderIssueScreen(
                      service: controllable,
                      shiftRepository: shifts,
                      issuer: testDispatcher(),
                      now: () => kTestNow,
                      initialPlace: SpecialOrderPlace.m1,
                      rosterWatch: rosters.watch,
                    ),
                  ),
                ),
                child: const Text('otwórz'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('otwórz'));
      await tester.pumpAndSettle();
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');
      await _submitAndConfirm(tester);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Rozkaz mógł zostać wydany'), findsOneWidget);
      expect(find.textContaining('sprawdź tablicę rozkazów'), findsOneWidget);
      // Limit czasu nie przerywa transakcji — zapis może dojść później.
      expect(find.textContaining('także dopiero za kilka minut'), findsOneWidget);
      expect(find.textContaining('nie został wydany'), findsNothing);
      await tester.tap(find.text('Zostań'));
      await tester.pumpAndSettle();
      expect(find.byType(SpecialOrderIssueScreen), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Wyjdź mimo to'));
      await tester.pumpAndSettle();
      expect(find.byType(SpecialOrderIssueScreen), findsNothing);
    });
  });

  group('miejsce (bez wartości domyślnej)', () {
    testWidgets('lista służb i podpowiedź numeru dopiero po wyborze M1/M2/STP; bez wyboru nic nie wychodzi', (
      tester,
    ) async {
      await service.issue(testOrder(number: '6', recipientUid: 'ktos'));
      await _pumpIssue(tester, service: service, shifts: shifts, choosePlace: null);

      expect(find.byKey(activeShiftTileKey('sh-kowalski')), findsNothing);
      expect(find.byKey(const ValueKey('recipient-needs-place')), findsOneWidget);
      expect(_fieldText(tester, _number), '');
      expect(find.textContaining('Najpierw wybierz oznaczenie miejsca — numeracja'), findsOneWidget);
      expect(find.byKey(const ValueKey('order-preview-missing')), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(const ValueKey('order-place-M1')), matching: find.byIcon(Icons.check_circle)),
        findsNothing,
      );

      await _check(tester, 's1b');
      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('• Nie wybrano oznaczenia miejsca (M1, M2 albo STP).'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('order-place-M1')));
      await tester.pumpAndSettle();
      expect(find.byKey(activeShiftTileKey('sh-kowalski')), findsOneWidget);
      expect(_fieldText(tester, _number), '7');
      expect(find.text('• Nie wybrano oznaczenia miejsca (M1, M2 albo STP).'), findsNothing);
    });

    testWidgets('wywołujący może podać miejsce z góry (initialPlace)', (tester) async {
      await _pumpIssue(tester, service: service, shifts: shifts, initialPlace: SpecialOrderPlace.m2, choosePlace: null);
      expect(find.byKey(activeShiftTileKey('sh-m2')), findsOneWidget);
      expect(find.byKey(activeShiftTileKey('sh-kowalski')), findsNothing);
      expect(_fieldText(tester, _number), '1');
    });
  });

  group('adresat: bieżący pociąg z płachty, powtórzone etykiety, nazwisko', () {
    testWidgets('kafel i „dla pociągu" biorą numer z żywej płachty i idą za jego zmianą', (tester) async {
      shifts.shifts = [
        testShift('sh-kowalski', uid: 'masz1', driver: 'Jan Kowalski', obieg: '5', train: '23', serviceNumber: '1001'),
        testShift('sh-zielinski', uid: 'masz2', driver: 'Ewa Zielińska', obieg: '8', train: '31'),
      ];
      final rosters = FakeRosterSource()..put(testRoster({'1001': '05024'}), line: 'M1');
      await _pumpIssue(tester, service: service, shifts: shifts, rosters: rosters);

      final kowalski = find.byKey(activeShiftTileKey('sh-kowalski'));
      final zielinska = find.byKey(activeShiftTileKey('sh-zielinski'));
      // Zmieniony przez instruktora numer, nie zamrożony „5/23".
      expect(find.descendant(of: kowalski, matching: find.text('05/024')), findsOneWidget);
      expect(find.text('5/23'), findsNothing);
      expect(find.descendant(of: kowalski, matching: find.textContaining(kShiftTrainFromStartNote)), findsNothing);
      // Służby bez dopasowania na płachcie: numer z rozpoczęcia, z dopiskiem.
      expect(
        find.descendant(of: zielinska, matching: find.text('Numer pociągu $kShiftTrainFromStartNote')),
        findsOneWidget,
      );

      await _pickShift(tester, 'sh-kowalski');
      expect(_fieldText(tester, _train), '05/024');

      rosters.put(testRoster({'1001': '05026'}), line: 'M1');
      await tester.pumpAndSettle();
      expect(_fieldText(tester, _train), '05/026');

      await _check(tester, 's1b');
      await _submitAndConfirm(tester);
      expect((await storedOrders(firestore)).single.trainLabel, '05/026');
    });

    testWidgets('dwie aktywne służby z tą samą etykietą: ostrzeżenie na obu kaflach i w podsumowaniu', (tester) async {
      shifts.shifts = [
        testShift('sh-kowalski', uid: 'masz1', driver: 'Jan Kowalski', obieg: '5', train: '23', serviceNumber: '1'),
        testShift('sh-zielinski', uid: 'masz2', driver: 'Ewa Zielińska', obieg: '8', train: '31', serviceNumber: '2'),
      ];
      final rosters = FakeRosterSource()..put(testRoster({'1': '05023', '2': '05023'}), line: 'M1');
      await _pumpIssue(tester, service: service, shifts: shifts, rosters: rosters);

      expect(
        find.descendant(
          of: find.byKey(activeShiftTileKey('sh-kowalski')),
          matching: find.text('Tę samą etykietę 05/023 ma też: Ewa Zielińska. Sprawdź nazwisko maszynisty.'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(activeShiftTileKey('sh-zielinski')),
          matching: find.text('Tę samą etykietę 05/023 ma też: Jan Kowalski. Sprawdź nazwisko maszynisty.'),
        ),
        findsOneWidget,
      );

      await _pickShift(tester, 'sh-zielinski');
      await _check(tester, 's1b');
      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('confirm-duplicate-label')), findsOneWidget);
      expect(
        find.descendant(of: find.byType(AlertDialog), matching: find.textContaining('ma też: Jan Kowalski')),
        findsOneWidget,
      );
    });

    testWidgets('służba bez nazwiska maszynisty: widoczna, ale nie da się jej wskazać jako adresata', (tester) async {
      shifts.shifts = [testShift('sh-anon', uid: 'masz5', driver: ' ', obieg: '4', train: '12')];
      await _pumpIssue(tester, service: service, shifts: shifts);

      expect(find.text('maszynista bez nazwiska'), findsOneWidget);
      expect(find.text('Służba bez nazwiska maszynisty — nie może być adresatem rozkazu.'), findsOneWidget);
      await _pickShift(tester, 'sh-anon');
      expect(find.text('Adresat'), findsNothing);
      expect(_previewLines(tester).last, 'Otrzymał: … — czeka na potwierdzenie');
    });
  });

  group('szukanie w liście służb', () {
    List<Shift> many() => [
          for (var i = 1; i <= 8; i++)
            testShift('sh-$i', uid: 'u$i', driver: i == 3 ? 'Jan Kowalski' : 'Maszynista $i', obieg: '$i', train: '${i}0'),
        ];

    testWidgets('po wyborze i „Zmień pociąg" pole szukania jest puste i lista pełna — żadnego ukrytego filtra', (
      tester,
    ) async {
      shifts.shifts = many();
      await _pumpIssue(tester, service: service, shifts: shifts);
      await tester.enterText(find.byKey(const ValueKey('shift-search')), 'Kowalski');
      await tester.pumpAndSettle();
      expect(find.byKey(activeShiftTileKey('sh-1')), findsNothing);
      expect(find.text('Szukanie „Kowalski": pokazano 1 z 8 służb.'), findsOneWidget);

      await _pickShift(tester, 'sh-3');
      await tester.tap(find.text('Zmień pociąg'));
      await tester.pumpAndSettle();

      expect(_fieldText(tester, const ValueKey('shift-search')), '');
      for (var i = 1; i <= 8; i++) {
        expect(find.byKey(activeShiftTileKey('sh-$i')), findsOneWidget, reason: 'sh-$i');
      }
    });

    testWidgets('lista skurczyła się do ≤ 6 (pole szukania znika) — zmiana listy zeruje filtr', (tester) async {
      shifts.shifts = many();
      await _pumpIssue(tester, service: service, shifts: shifts);
      await tester.enterText(find.byKey(const ValueKey('shift-search')), 'Kowalski');
      await tester.pumpAndSettle();

      shifts.shifts = many().take(5).toList();
      await tester.tap(find.byTooltip('Odśwież listę służb'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('shift-search')), findsNothing);
      for (var i = 1; i <= 5; i++) {
        expect(find.byKey(activeShiftTileKey('sh-$i')), findsOneWidget, reason: 'sh-$i');
      }
    });
  });

  group('brak połączenia', () {
    testWidgets('lista dnia z pamięci urządzenia: baner, numer NIE podpowiadany; po odpowiedzi serwera — podpowiedź', (
      tester,
    ) async {
      final day = StreamController<SpecialOrdersSnapshot>();
      addTearDown(day.close);
      final controllable = ControllableOrderService(firestore)..dayStream = (date, call) => day.stream;
      final six = SpecialOrder.fromFirestore('o6', testOrder(number: '6', recipientUid: 'ktos').toFirestore());
      await _pumpIssue(tester, service: controllable, shifts: shifts);

      day.add(cacheSnapshot([six]));
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('issue-offline')), findsOneWidget);
      expect(find.text(kSpecialOrdersOfflineNotice), findsOneWidget);
      expect(_fieldText(tester, _number), '');
      expect(find.textContaining('Brak połączenia z serwerem — brak podpowiedzi'), findsOneWidget);

      day.add(serverSnapshot([six]));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('issue-offline')), findsNothing);
      expect(_fieldText(tester, _number), '7');
    });

    testWidgets('lista służb i sprawdzenie adresata idą z serwera; widać godzinę wczytania listy', (tester) async {
      await _pumpIssue(tester, service: service, shifts: shifts);
      expect(shifts.fromServerCalls, shifts.calls);
      expect(find.text('Lista służb z serwera, godz. 14:05'), findsOneWidget);

      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');
      final before = shifts.fromServerCalls;
      await _submitAndConfirm(tester);
      expect(shifts.fromServerCalls, before + 1);
      expect(shifts.fromServerCalls, shifts.calls);
      expect(await storedOrders(firestore), hasLength(1));
    });
  });

  group('północ w trakcie wypełniania', () {
    testWidgets('data, podpowiedź numeru i nasłuch przechodzą na nowy dzień; rozkaz ma datę z chwili wydania', (
      tester,
    ) async {
      var now = DateTime(2026, 11, 29, 23, 59);
      final controllable = ControllableOrderService(firestore);
      await controllable.issue(
        testOrder(number: '3', recipientUid: 'ktos', orderDate: '2026-11-30', issuedAt: DateTime(2026, 11, 30, 0, 0)),
      );
      await _pumpIssue(tester, service: controllable, shifts: shifts, now: () => now);
      expect(find.text('29.11.2026'), findsOneWidget);
      expect(_fieldText(tester, _number), '1');

      now = DateTime(2026, 11, 30, 0, 1);
      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();

      expect(find.text('30.11.2026'), findsOneWidget);
      expect(controllable.watchedDates.last, '2026-11-30');
      expect(_fieldText(tester, _number), '4');

      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');
      await _submitAndConfirm(tester);
      final stored = (await storedOrders(firestore)).last;
      expect(stored.orderDate, '2026-11-30');
      expect(stored.number, '4');
    });

    testWidgets('północ między podsumowaniem a zatwierdzeniem: rozkaz nie wychodzi z wczorajszym numerem', (tester) async {
      var now = DateTime(2026, 11, 29, 23, 59);
      await _pumpIssue(tester, service: service, shifts: shifts, now: () => now);
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');
      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();

      now = DateTime(2026, 11, 30, 0, 0, 30);
      await tester.tap(find.byKey(_confirm));
      await tester.pumpAndSettle();
      expect(await storedOrders(firestore), isEmpty);
      expect(find.textContaining('minęła północ'), findsOneWidget);
    });
  });

  group('numer: zamrożony tylko na czas podsumowania i zapisu', () {
    testWidgets('po „Wróć do formularza" numer niewpisany ręcznie znów idzie za podpowiedzią', (tester) async {
      await service.issue(testOrder(number: '6', recipientUid: 'ktos'));
      await service.issue(testOrder(kind: SpecialOrderKind.o, number: '40', recipientUid: 'ktos'));
      await _pumpIssue(tester, service: service, shifts: shifts);
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');
      expect(_fieldText(tester, _number), '7');

      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();
      // W trakcie podsumowania inny dyspozytor wydaje S nr 7 — wydający
      // zatwierdza numer, który widzi, więc pole się nie zmienia.
      await service.issue(testOrder(number: '7', recipientUid: 'ktos', issuedByUid: 'dysp2'));
      await tester.pumpAndSettle();
      expect(_fieldText(tester, _number), '7');

      await tester.tap(find.text('Wróć do formularza'));
      await tester.pumpAndSettle();
      expect(_fieldText(tester, _number), '8');
      await tester.tap(find.byKey(const ValueKey('order-kind-O')));
      await tester.pumpAndSettle();
      expect(_fieldText(tester, _number), '41');
      expect(find.textContaining('Podpowiedź: kolejny numer'), findsOneWidget);

      // Numer wpisany ręcznie nie jest „podpowiedzią".
      await _fill(tester, _number, '15');
      expect(find.textContaining('Podpowiedź:'), findsNothing);
      expect(find.text('Numer wpisany ręcznie. Kolejny wolny wg dzisiejszej listy O (M1): 41.'), findsOneWidget);
    });
  });

  group('wydanie: adresat zniknął, podgląd, godzina w treści', () {
    testWidgets('lista służb odświeżyła się w trakcie podsumowania bez adresata: komunikat, nic nie wychodzi', (
      tester,
    ) async {
      final controllable = ControllableOrderService(firestore);
      await _pumpIssue(tester, service: controllable, shifts: shifts);
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');

      shifts.gate = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('shifts-refresh-selected')));
      await tester.pump();
      await tester.tap(find.byKey(_submit));
      // Bez pumpAndSettle: kręci się kółko odświeżania, a po 12 s czekania
      // odczyt służb kończy się limitem czasu — test sprawdzałby wtedy co
      // innego niż odświeżenie listy.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(AlertDialog), findsOneWidget);

      shifts.shifts = [_activeShifts()[1]];
      shifts.gate!.complete();
      shifts.gate = null;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byKey(_confirm));
      await tester.pumpAndSettle();

      expect(controllable.issueCalls, 0);
      expect(await storedOrders(firestore), isEmpty);
      expect(find.textContaining('Rozkaz NIE został wydany: wybrany pociąg zniknął z listy'), findsOneWidget);
    });

    testWidgets('podgląd jest oznaczony jako niewydany; na szerokim ekranie błąd wydania widać też przy podglądzie', (
      tester,
    ) async {
      final controllable = ControllableOrderService(firestore)..issueErrors.add(firestoreError('unavailable'));
      await _pumpIssue(tester, service: controllable, shifts: shifts);
      useTallScreen(tester, width: 1400);
      await tester.pumpAndSettle();

      final preview = find.byKey(const ValueKey('order-preview'));
      expect(tester.widget<SpecialOrderDocument>(preview).draft, isTrue);
      expect(find.descendant(of: preview, matching: find.text(SpecialOrderDocument.draftLabel)), findsOneWidget);
      expect(find.descendant(of: preview, matching: find.text('Czeka na potwierdzenie')), findsNothing);

      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');
      await _submitAndConfirm(tester);

      final nearPreview = find.byKey(const ValueKey('issue-error-preview'));
      expect(nearPreview, findsOneWidget);
      expect(tester.getTopLeft(nearPreview).dx, greaterThan(tester.getTopLeft(find.byKey(_number)).dx + 400));
      expect(find.byKey(const ValueKey('issue-error')), findsOneWidget);
    });

    testWidgets('godzina w treści rozkazu: „25:99" zatrzymuje wydanie, „14.06" trafia jako 14:06', (tester) async {
      await _pumpIssue(tester, service: service, shifts: shifts);
      await tester.tap(find.byKey(const ValueKey('order-kind-O')));
      await tester.pumpAndSettle();
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 'o2a');
      for (final e in {'szlak': 'a7a8', 'km': '5,1', 'minuty': '5', 'godzina': '25:99', 'dalej': 'na widoczność'}.entries) {
        await _fill(tester, orderFieldKey('o2a', e.key), e.value);
      }
      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Godzina w formacie GG:MM'), findsOneWidget);
      expect(find.textContaining('godzina w formacie GG:MM: Do godziny'), findsOneWidget);

      await _fill(tester, orderFieldKey('o2a', 'godzina'), '14.06');
      await _submitAndConfirm(tester);
      expect((await storedOrders(firestore)).single.clauses.single.text, contains('do godziny 14:06 '));
    });
  });

  group('podsumowanie: treść zamrożona do zatwierdzenia', () {
    testWidgets('zmiana płachty przy otwartym podsumowaniu: wychodzi dokładnie zatwierdzony pociąg', (tester) async {
      shifts.shifts = [
        testShift('sh-kowalski', uid: 'masz1', driver: 'Jan Kowalski', obieg: '5', train: '23', serviceNumber: '1001'),
      ];
      final rosters = FakeRosterSource()..put(testRoster({'1001': '05024'}), line: 'M1');
      await _pumpIssue(tester, service: service, shifts: shifts, rosters: rosters);
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');

      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      expect(find.descendant(of: dialog, matching: find.textContaining('Pociąg: 05/024', findRichText: true)),
          findsOneWidget);

      // Instruktor zmienia numer w chwili, gdy dyspozytor patrzy na okno.
      rosters.put(testRoster({'1001': '05026'}), line: 'M1');
      await tester.pumpAndSettle();
      expect(_fieldText(tester, _train), '05/024');

      await tester.tap(find.byKey(_confirm));
      await tester.pumpAndSettle();
      expect((await storedOrders(firestore)).single.trainLabel, '05/024');
    });

    testWidgets('po „Wróć do formularza" zmiana płachty z czasu podsumowania trafia do pola', (tester) async {
      shifts.shifts = [
        testShift('sh-kowalski', uid: 'masz1', driver: 'Jan Kowalski', obieg: '5', train: '23', serviceNumber: '1001'),
      ];
      final rosters = FakeRosterSource()..put(testRoster({'1001': '05024'}), line: 'M1');
      await _pumpIssue(tester, service: service, shifts: shifts, rosters: rosters);
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');
      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();
      rosters.put(testRoster({'1001': '05026'}), line: 'M1');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Wróć do formularza'));
      await tester.pumpAndSettle();
      expect(_fieldText(tester, _train), '05/026');
      expect(await storedOrders(firestore), isEmpty);
    });

    testWidgets('odświeżenie listy służb w trakcie podsumowania (adresat zostaje) nie podmienia pociągu', (tester) async {
      await _pumpIssue(tester, service: service, shifts: shifts);
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');

      shifts.gate = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('shifts-refresh-selected')));
      await tester.pump();
      await tester.tap(find.byKey(_submit));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.descendant(of: find.byType(AlertDialog), matching: find.textContaining('Pociąg: 5/23', findRichText: true)),
          findsOneWidget);

      // Ta sama służba, inny numer pociągu (np. poprawiony na dokumencie).
      shifts.shifts = [
        testShift('sh-kowalski', uid: 'masz1', driver: 'Jan Kowalski', obieg: '5', train: '24'),
        _activeShifts()[1],
      ];
      shifts.gate!.complete();
      shifts.gate = null;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // Lista się odświeżyła (już bez kółka), adresat na niej jest.
      expect(find.text('Sprawdź służby'), findsOneWidget);
      await tester.tap(find.byKey(_confirm));
      await tester.pumpAndSettle();

      final stored = (await storedOrders(firestore)).single;
      expect(stored.trainLabel, '5/23');
      expect(stored.recipientUid, 'masz1');
    });
  });

  group('północ tuż przed wydaniem (przed spojrzeniem na zegar)', () {
    testWidgets('północ minęła, zegar formularza jeszcze nie tyknął: nic nie wychodzi z wczorajszym numerem', (
      tester,
    ) async {
      var now = DateTime(2026, 11, 29, 23, 59, 50);
      final controllable = ControllableOrderService(firestore);
      await controllable.issue(
        testOrder(number: '3', recipientUid: 'ktos', orderDate: '2026-11-30', issuedAt: DateTime(2026, 11, 30, 0, 0)),
      );
      await _pumpIssue(tester, service: controllable, shifts: shifts, now: () => now);
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');
      expect(_fieldText(tester, _number), '1');

      // 00:00:05 — bez 20 s czekania na zegar formularza.
      now = DateTime(2026, 11, 30, 0, 0, 5);
      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(controllable.issueCalls, 1);
      expect(find.textContaining('minęła północ'), findsOneWidget);
      expect(controllable.watchedDates.last, '2026-11-30');

      // Nasłuch nowej doby podpowiada numer od nowa; dopiero teraz wychodzi.
      expect(_fieldText(tester, _number), '4');
      await _submitAndConfirm(tester);
      final stored = (await storedOrders(firestore)).last;
      expect(stored.orderDate, '2026-11-30');
      expect(stored.number, '4');
    });
  });

  group('wynik nieznany: ponowienie i spóźniony zapis', () {
    testWidgets('serwer nie ma rozkazu, ale ponowienie nie poszło: dalej „nie wiadomo", nie „NIE został wydany"', (
      tester,
    ) async {
      final controllable = ControllableOrderService(firestore)..issueErrors.add(TimeoutException('x'));
      await _pumpIssue(tester, service: controllable, shifts: shifts);
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');
      await _submitAndConfirm(tester);
      expect(find.text('Nie wiadomo, czy rozkaz został wydany'), findsOneWidget);

      // Sprawdzenie służby adresata przed ponowieniem się nie udaje.
      shifts.fail = true;
      await tester.tap(find.text('Sprawdź i ponów'));
      await tester.pumpAndSettle();
      expect(controllable.issueCalls, 1);
      expect(find.text('Nie wiadomo, czy rozkaz został wydany'), findsOneWidget);
      expect(find.textContaining('NIE został wydany'), findsNothing);
      expect(find.textContaining('Pierwsza próba mogła jeszcze dotrzeć do serwera'), findsOneWidget);
      expect(_fieldEnabled(tester, _train), isFalse);
      expect(tester.widget<FilledButton>(find.byKey(_submit)).onPressed, isNull);

      // Pierwsza transakcja dochodzi z opóźnieniem — ekran sam to pokazuje.
      await SpecialOrderSyncService(firestore: firestore)
          .issue(controllable.issueOrders.single, id: controllable.issueIds.single);
      await tester.pumpAndSettle();
      expect(find.text('Rozkaz jednak został wydany'), findsOneWidget);
      expect(find.text('Nie wiadomo, czy rozkaz został wydany'), findsNothing);
    });

    testWidgets('„pewny" błąd po zatwierdzonym zapisie: serwer ma rozkaz — formularz mówi „jednak wydany"', (
      tester,
    ) async {
      final controllable = ControllableOrderService(firestore)
        ..issueErrors.add(firestoreError('unavailable'))
        ..issueWritesBeforeFailing = true;
      await _pumpIssue(tester, service: controllable, shifts: shifts);
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');
      await _submitAndConfirm(tester);

      expect(await storedOrders(firestore), hasLength(1));
      expect(find.text('Rozkaz jednak został wydany'), findsOneWidget);
      expect(find.textContaining('NIE został wydany'), findsNothing);
      // Nie da się wydać drugiego egzemplarza ze zmienioną treścią.
      expect(_fieldEnabled(tester, _train), isFalse);
      expect(tester.widget<FilledButton>(find.byKey(_submit)).onPressed, isNull);
    });

    testWidgets('stan serwera przyszedł w trakcie nieudanego sprawdzania: ekran od razu mówi „jednak wydany"', (
      tester,
    ) async {
      final day = StreamController<SpecialOrdersSnapshot>();
      addTearDown(day.close);
      final controllable = ControllableOrderService(firestore)
        ..issueErrors.add(TimeoutException('x'))
        ..issueWritesBeforeFailing = true
        ..dayStream = (date, call) => call == 0 ? day.stream : null;
      await _pumpIssue(tester, service: controllable, shifts: shifts);
      day.add(serverSnapshot(const []));
      await tester.pumpAndSettle();
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');
      await _submitAndConfirm(tester);
      expect(find.text('Nie wiadomo, czy rozkaz został wydany'), findsOneWidget);
      final stored = (await storedOrders(firestore)).single;

      controllable
        ..getGate = Completer<void>()
        ..getErrors.add(firestoreError('unavailable'));
      await tester.tap(find.text('Sprawdź i ponów'));
      await tester.pump();
      day.add(serverSnapshot([stored]));
      await tester.pump();
      controllable.getGate!.complete();
      await tester.pumpAndSettle();

      expect(find.text('Rozkaz jednak został wydany'), findsOneWidget);
      expect(controllable.issueCalls, 1);
    });

    testWidgets('ponowienie trafiło na pierwotny dokument: szczegóły pokazują PIERWOTNĄ godzinę wydania', (tester) async {
      var now = kTestNow;
      final controllable = ControllableOrderService(firestore)..issueErrors.add(TimeoutException('x'));
      await _pumpIssue(tester, service: controllable, shifts: shifts, now: () => now);
      await _pickShift(tester, 'sh-kowalski');
      await _check(tester, 's1b');
      await _submitAndConfirm(tester);

      // Sprawdzenie: serwer jeszcze nie ma. Pierwsza transakcja dochodzi
      // w chwili, gdy ponowienie jest już w drodze.
      now = DateTime(2026, 11, 29, 14, 7);
      controllable.issueGate = Completer<void>();
      await tester.tap(find.text('Sprawdź i ponów'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(controllable.issueCalls, 2);
      await SpecialOrderSyncService(firestore: firestore)
          .issue(controllable.issueOrders.first, id: controllable.issueIds.first);
      controllable.issueGate!.complete();
      await tester.pumpAndSettle();

      final stored = (await storedOrders(firestore)).single;
      expect(stored.issuedAt, kTestNow);
      final detail = tester.widget<SpecialOrderDetailScreen>(find.byType(SpecialOrderDetailScreen));
      expect(detail.initialOrder!.issuedAt, kTestNow);
    });
  });

  group('„Wydaj taki sam innemu pociągowi"', () {
    testWidgets('treść przeniesiona, adresat pusty, numer z podpowiedzi; nowy rozkaz ma tę samą treść', (tester) async {
      final sourceId = await service.issue(
        testOrder(
          number: '4',
          clauses: [
            SpecialOrderClause.fromTemplate(kSpecialOrderTemplateS, 's1a', values: {'semafor': 'KY22'}),
            SpecialOrderClause.fromTemplate(kSpecialOrderTemplateS, 's4b', values: {'tor': '2', 'od': 'KY22', 'do': 'A7'}),
          ],
        ),
      );
      final source = (await service.get(sourceId))!;
      await _pumpIssue(tester, service: service, shifts: shifts, copyFrom: source);

      expect(find.textContaining('Treść przeniesiona z rozkazu S nr 4'), findsOneWidget);
      expect(_fieldText(tester, _number), '5');
      expect(_fieldText(tester, _train), '');
      expect(find.text('Adresat'), findsNothing);
      expect(_fieldText(tester, orderFieldKey('s1a', 'semafor')), 'KY22');
      expect(_fieldText(tester, orderFieldKey('s4b', 'od')), 'KY22');

      // Bez wskazania pociągu kopia nie wyjdzie do poprzedniego adresata.
      await tester.tap(find.byKey(_submit));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(await storedOrders(firestore), hasLength(1));

      await _pickShift(tester, 'sh-zielinski');
      await _submitAndConfirm(tester);

      final copy = (await storedOrders(firestore)).last;
      expect(copy.id, isNot(sourceId));
      expect(copy.number, '5');
      expect(copy.recipientUid, 'masz2');
      expect(copy.trainLabel, '8/31');
      expect(copy.clauses.map((c) => c.text), source.clauses.map((c) => c.text));
    });
  });

  group('dostęp i wyjście', () {
    testWidgets('konto bez uprawnienia nie widzi formularza', (tester) async {
      await _pumpIssue(tester, service: service, shifts: shifts, issuer: testDriver(), choosePlace: null);
      expect(find.textContaining('nie ma uprawnienia do wydawania rozkazów'), findsOneWidget);
      expect(find.byKey(_submit), findsNothing);
    });

    testWidgets('wyjście z zaczętego rozkazu wymaga potwierdzenia', (tester) async {
      useTallScreen(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => SpecialOrderIssueScreen(
                      service: service,
                      shiftRepository: shifts,
                      issuer: testDispatcher(),
                      now: () => kTestNow,
                    ),
                  ),
                ),
                child: const Text('otwórz'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('otwórz'));
      await tester.pumpAndSettle();
      await _check(tester, 's1b');

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Porzucić niewydany rozkaz?'), findsOneWidget);
      await tester.tap(find.text('Zostań'));
      await tester.pumpAndSettle();
      expect(find.byType(SpecialOrderIssueScreen), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Porzuć'));
      await tester.pumpAndSettle();
      expect(find.byType(SpecialOrderIssueScreen), findsNothing);
    });
  });
}
