import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/special_order.dart';
import 'package:maszynista_metra/models/special_order_template.dart';
import 'package:maszynista_metra/services/special_order_sync_service.dart';

SpecialOrderClause _s(String id, [Map<String, String> values = const {}]) =>
    SpecialOrderClause.fromTemplate(kSpecialOrderTemplateS, id, values: values);

SpecialOrderClause _o(String id, [Map<String, String> values = const {}, List<Map<String, String>> rows = const []]) =>
    SpecialOrderClause.fromTemplate(kSpecialOrderTemplateO, id, values: values, rows: rows);

SpecialOrder _order({
  SpecialOrderKind kind = SpecialOrderKind.s,
  SpecialOrderPlace place = SpecialOrderPlace.m1,
  String station = '',
  String number = '7',
  List<SpecialOrderClause>? clauses,
  String recipientUid = 'masz1',
  String orderDate = '2026-11-29',
  DateTime? issuedAt,
}) =>
    SpecialOrder(
      kind: kind,
      templateVersion: specialOrderTemplateFor(kind).version,
      place: place,
      station: station,
      number: number,
      trainLabel: '5/23',
      orderDate: orderDate,
      clauses: clauses ?? [_s('s1b')],
      issuedByUid: 'dysp1',
      issuedByName: 'Nowak',
      issuedAt: issuedAt ?? DateTime(2026, 11, 29, 14, 5),
      recipientUid: recipientUid,
      recipientName: 'Kowalski',
    );

void main() {
  group('wzór rozkazu S — brzmienie punktów', () {
    test('ma pięć działów o ustalonych tytułach i komplet punktów', () {
      expect(kSpecialOrderTemplateS.sections.map((s) => s.title).toList(), [
        '1. Zezwalam:',
        '2. Zezwalam wjechać:',
        '3. Nakazuję:',
        '4.',
        '5.',
      ]);
      expect(kSpecialOrderTemplateS.allClauses.map((c) => c.id).toList(), [
        's1a', 's1b', 's1c', 's1d', //
        's2a', 's2b', 's2c', 's2d', //
        's3a', 's3b', 's3c', //
        's4a', 's4b', //
        's5a',
      ]);
    });

    test('dział 1 — Zezwalam', () {
      expect(_s('s1a', {'semafor': 'ky22'}).text,
          'przejechać obok wskazującego sygnał „STÓJ" (wątpliwy) semafora KY22');
      expect(_s('s1b').text,
          'przejechać przez wskazujące sygnał „STÓJ" odcinki AOP do najbliższej czynnej pętli SOP');
      expect(_s('s1c', {'tor': '2'}).text, 'wyjechać z toru stacyjnego nr 2 nie posiadającego semafora');
      expect(_s('s1d', {'szlak': 'b1'}).text, 'wjechać z toru szlakowego B1');
    });

    test('dział 2 — Zezwalam wjechać', () {
      expect(_s('s2a', {'szlak': 'B1'}).text, 'na tor szlakowy B1 w kierunku niewłaściwym');
      expect(_s('s2b', {'stacja': 'a7'}).text, 'na stację metra A7');
      expect(_s('s2c', {'tor': '1'}).text, 'na tor zajęty 1');
      expect(_s('s2d', {'tor': '2'}).text, 'na tor szlakowy 2 w celu wykonania pracy manewrowej');
    });

    test('dział 3 — Nakazuję', () {
      expect(_s('s3a', {'semafor': 'KY22', 'stacja': 'A1'}).text,
          'zatrzymać się przed następnym w kierunku jazdy semaforem KY22 na stacji A1');
      expect(_s('s3b', {'stacja': 'A11'}).text, 'zatrzymać się przy peronie stacji metra A11');
      expect(_s('s3c', {'tor': '3'}).text, 'zatrzymać się na torze 3');
    });

    test('działy 4 i 5 — zamknięcie toru, ruch dwukierunkowy, inne polecenia', () {
      expect(_s('s4a', {'tor': '1', 'od': 'A5', 'do': 'km 3,2'}).text, 'Tor 1 od A5 do KM 3,2 jest zamknięty');
      expect(_s('s4b', {'tor': '2', 'od': 'KY22', 'do': 'A7'}).text,
          'Na torze 2 od KY22 do A7 prowadzony jest ruch dwukierunkowy do odwołania');
      expect(_s('s5a', {'tresc': 'Zachować szczególną ostrożność'}).text,
          'Inne polecenia: Zachować szczególną ostrożność');
    });
  });

  group('wzór rozkazu O — brzmienie punktów', () {
    test('ma cztery działy i komplet punktów', () {
      expect(kSpecialOrderTemplateO.sections.map((s) => s.title).toList(), [
        '1. Nakazuję:',
        '2. Zezwalam:',
        '3.',
        '4.',
      ]);
      expect(kSpecialOrderTemplateO.allClauses.map((c) => c.id).toList(), [
        'o1a', 'o1b', 'o1c', 'o1d', 'o1e', 'o1f', //
        'o2a', 'o2b', 'o2c', 'o2d', //
        'o3a', //
        'o4a',
      ]);
    });

    test('dział 1 — Nakazuję', () {
      expect(_o('o1a', {'tor': '1', 'od': '3,2', 'do': 'a7'}).text,
          'jechać ostrożnie, trzecia szyna toru 1 pod napięciem od km/st. 3,2 do km/st. A7');
      expect(_o('o1b', {'od': 'A1', 'do': 'A7'}).text,
          'wykonać jazdę próbną od km/st. A1 do km/st. A7 po przerwie w ruchu pasażerskim');
      expect(_o('o1c').text, 'wykonać pracę pociągu pogotowia, zgodnie z ustnym poleceniem');
      expect(_o('o1d', {'petla': 'A1-A7-A1'}).text, 'wykonać pracę pociągu doświadczalnego w pętli A1-A7-A1');
      expect(_o('o1e', {'stacje': 'A1-A7-A1'}).text, 'wykonać pracę pociągu wahadłowego pomiędzy stacjami A1-A7-A1');
    });

    test('tabela „zmniejszyć szybkość jazdy": każdy wiersz w osobnej linii', () {
      final clause = _o('o1f', const {}, [
        {'miejsce': 'na szlaku A7–A8', 'od': '5,1', 'do': '5,4', 'predkosc': '30', 'powod': 'pęknięta szyna'},
        {'miejsce': 'na stacji metra A11', 'od': '8,0', 'do': '8,1', 'predkosc': '15', 'powod': 'prace'},
      ]);
      expect(clause.text.split('\n'), [
        'zmniejszyć szybkość jazdy:',
        '— na szlaku A7–A8 od km 5,1 do km 5,4 do 30 km/h z powodu: pęknięta szyna',
        '— na stacji metra A11 od km 8,0 do km 8,1 do 15 km/h z powodu: prace',
      ]);
      expect(clause.rows, hasLength(2));
    });

    test('dział 2 — Zezwalam', () {
      expect(
        _o('o2a', {'szlak': 'b1', 'km': '3,2', 'minuty': '10', 'godzina': '14:30', 'dalej': 'do stacji A7'}).text,
        'zatrzymać się na szlaku B1 na km 3,2 na minut 10 do godziny 14:30 i kontynuować jazdę do stacji A7',
      );
      expect(_o('o2b', {'tor': '2', 'od': 'A5', 'do': 'A7'}).text,
          'wjechać na tor zamknięty 2 i prowadzić roboty na odcinku od km/st. A5 do km/st. A7');
      expect(_o('o2c', {'po': 'przejeździe pociągu 12'}).text, 'na wjazd na tor po przejeździe pociągu 12');
      expect(_o('o2d', {'stacje': 'A1-A6'}).text, 'przejechać bez zatrzymania przy peronie stacji A1-A6');
    });

    test('działy 3 i 4 — brak potwierdzenia przyjazdu, inne polecenia', () {
      expect(_o('o3a', {'pociag': '12', 'stacja': 'a7'}).text,
          'Nie otrzymałem potwierdzenia przyjazdu poc. 12 do stacji A7 jechać na widoczność.');
      expect(_o('o4a', {'tresc': 'Jazda z prędkością do 20 km/h'}).text,
          'Inne polecenia: Jazda z prędkością do 20 km/h');
    });
  });

  group('wzory — spójność definicji', () {
    for (final template in [kSpecialOrderTemplateS, kSpecialOrderTemplateO]) {
      test('${template.kind.code}: każde miejsce {klucz} we wzorze ma pole i odwrotnie', () {
        final ids = <String>{};
        for (final clause in template.allClauses) {
          expect(ids.add(clause.id), isTrue, reason: 'zdublowany id ${clause.id}');
          final placeholders = RegExp(r'\{(\w+)\}').allMatches(clause.pattern).map((m) => m.group(1)!).toSet();
          expect(placeholders, clause.fields.map((f) => f.key).toSet(), reason: clause.id);
          final table = clause.table;
          if (table != null) {
            final rowKeys = RegExp(r'\{(\w+)\}').allMatches(table.rowPattern).map((m) => m.group(1)!).toSet();
            expect(rowKeys, table.columns.map((c) => c.key).toSet(), reason: '${clause.id} (tabela)');
          }
        }
      });
    }

    test('nieznany punkt to błąd, a nie pusty tekst', () {
      expect(() => SpecialOrderClause.fromTemplate(kSpecialOrderTemplateS, 'o1a'), throwsArgumentError);
    });

    test('brakujące pola są wymieniane po etykiecie; komplet = pusta lista', () {
      final s3a = kSpecialOrderTemplateS.clause('s3a')!;
      expect(missingOrderClauseFields(s3a, {'semafor': 'KY22', 'stacja': '  '}), ['Stacja']);
      expect(missingOrderClauseFields(s3a, {'semafor': 'KY22', 'stacja': 'A1'}), isEmpty);
      expect(missingOrderClauseFields(kSpecialOrderTemplateS.clause('s1b')!, const {}), isEmpty);

      final o1f = kSpecialOrderTemplateO.clause('o1f')!;
      expect(missingOrderClauseFields(o1f, const {}), ['co najmniej jeden wiersz tabeli']);
      expect(
        missingOrderClauseFields(o1f, const {}, rows: [
          {'miejsce': 'na szlaku A7–A8', 'od': '5,1', 'do': '5,4', 'predkosc': '', 'powod': 'x'},
        ]),
        ['Do km/h (wiersz 1)'],
      );
    });
  });

  group('treść rozkazu', () {
    test('układ jak na papierowym wzorze: nagłówek, działy, podpisy', () {
      final order = _order(
        station: 'A7',
        clauses: [_s('s1a', {'semafor': 'KY22'}), _s('s1c', {'tor': '2'}), _s('s3b', {'stacja': 'A11'})],
      );
      expect(specialOrderLines(order), [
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
        'Wydał: Nowak, godz. 14:05',
        'Otrzymał: Kowalski — czeka na potwierdzenie',
      ]);
    });

    test('rozkaz dyspozytora nie ma stacji; „Przekazał" pojawia się tylko, gdy ktoś przekazywał', () {
      final base = _order(kind: SpecialOrderKind.o, clauses: [_o('o1c')]);
      expect(specialOrderLines(base)[1], 'M1');
      expect(specialOrderLines(base).where((l) => l.startsWith('Przekazał')), isEmpty);

      final relayed = SpecialOrder(
        kind: base.kind,
        templateVersion: base.templateVersion,
        place: base.place,
        number: base.number,
        trainLabel: base.trainLabel,
        orderDate: base.orderDate,
        clauses: base.clauses,
        issuedByUid: base.issuedByUid,
        issuedByName: base.issuedByName,
        issuedAt: base.issuedAt,
        relayedByName: 'Wiśniewski',
        relayedAt: DateTime(2026, 11, 29, 14, 6),
        recipientUid: base.recipientUid,
        recipientName: base.recipientName,
      );
      final lines = specialOrderLines(SpecialOrder.fromFirestore('x', relayed.toFirestore()));
      expect(lines.sublist(lines.length - 3), [
        'Wydał: Nowak, godz. 14:05',
        'Przekazał: Wiśniewski, godz. 14:06',
        'Otrzymał: Kowalski — czeka na potwierdzenie',
      ]);
    });

    test('zapis i odczyt z Firestore nie zmieniają ani jednej linii treści', () {
      final order = _order(
        kind: SpecialOrderKind.o,
        place: SpecialOrderPlace.stp,
        clauses: [
          _o('o1f', const {}, [
            {'miejsce': 'na szlaku A7–A8', 'od': '5,1', 'do': '5,4', 'predkosc': '30', 'powod': 'szyna'},
          ]),
          _o('o3a', {'pociag': '12', 'stacja': 'A7'}),
        ],
      );
      final restored = SpecialOrder.fromFirestore('abc', order.toFirestore());
      expect(specialOrderLines(restored), specialOrderLines(order));
      expect(restored.id, 'abc');
      expect(restored.place, SpecialOrderPlace.stp);
      expect(restored.clauses.first.rows.single['predkosc'], '30');
      expect(restored.status, SpecialOrderStatus.issued);
    });

    test('treść punktu pochodzi z zapisu, nie ze wzoru — zmiana wzoru nie zmienia wydanego rozkazu', () {
      final restored = SpecialOrder.fromFirestore('abc', {
        ..._order().toFirestore(),
        'clauses': [
          {'templateId': 's1b', 'sectionTitle': '1. Zezwalam:', 'text': 'brzmienie z dnia wydania'},
        ],
      });
      expect(specialOrderLines(restored), contains('  • brzmienie z dnia wydania'));
    });
  });

  group('podpowiedź numeru rozkazu', () {
    test('o jeden większy od najwyższego numeru tego samego rodzaju i miejsca', () {
      final orders = [
        _order(number: '3'),
        _order(number: '11'),
        _order(number: '40', kind: SpecialOrderKind.o),
        _order(number: '90', place: SpecialOrderPlace.m2),
        _order(number: '12a'),
      ];
      expect(suggestNextOrderNumber(orders, kind: SpecialOrderKind.s, place: SpecialOrderPlace.m1), '12');
      expect(suggestNextOrderNumber(orders, kind: SpecialOrderKind.o, place: SpecialOrderPlace.m1), '41');
      expect(suggestNextOrderNumber(const [], kind: SpecialOrderKind.s, place: SpecialOrderPlace.stp), '1');
    });
  });

  group('SpecialOrderSyncService', () {
    late FakeFirebaseFirestore firestore;
    late SpecialOrderSyncService service;

    setUp(() {
      firestore = FakeFirebaseFirestore();
      service = SpecialOrderSyncService(firestore: firestore);
    });

    test('wydanie → adresat widzi rozkaz na żywo → potwierdzenie widzi wydający', () async {
      final id = await service.issue(_order());
      await service.issue(_order(recipientUid: 'ktos_inny', number: '8'));

      final mine = await service.watchForRecipient('masz1').first;
      expect(mine.map((o) => o.id), [id]);
      expect(mine.single.awaitsAcknowledgement, isTrue);

      await service.acknowledge(id, receiverName: 'Kowalski', at: DateTime(2026, 11, 29, 14, 7));

      final board = await service.watchIssuedOn('2026-11-29').first;
      final acknowledged = board.firstWhere((o) => o.id == id);
      expect(acknowledged.status, SpecialOrderStatus.acknowledged);
      expect(specialOrderLines(acknowledged).last, 'Otrzymał: Kowalski, godz. 14:07');
      // Drugi rozkaz dalej czeka — potwierdzenie dotyczy tylko jednego.
      expect(board.firstWhere((o) => o.id != id).awaitsAcknowledgement, isTrue);
    });

    test('odwołanie zostawia treść do wglądu i dopisuje, kto i kiedy odwołał', () async {
      final id = await service.issue(_order());
      await service.revoke(id, byUid: 'dysp1', byName: 'Nowak', at: DateTime(2026, 11, 29, 15, 0), reason: 'pomyłka');
      final order = (await service.get(id))!;
      expect(order.status, SpecialOrderStatus.revoked);
      expect(specialOrderLines(order).last, 'ODWOŁANY: Nowak, godz. 15:00 — pomyłka');
      expect(specialOrderLines(order), contains('1. Zezwalam:'));
    });

    test('tablica dnia: najnowsze pierwsze, inne dni pominięte', () async {
      await service.issue(_order(number: '1', issuedAt: DateTime(2026, 11, 29, 9, 0)));
      await service.issue(_order(number: '2', issuedAt: DateTime(2026, 11, 29, 12, 0)));
      await service.issue(_order(number: '9', orderDate: '2026-11-28', issuedAt: DateTime(2026, 11, 28, 23, 0)));
      final board = await service.watchIssuedOn('2026-11-29').first;
      expect(board.map((o) => o.number), ['2', '1']);
    });

    test('komunikaty błędów zapisu mówią, co zrobić', () {
      expect(describeSpecialOrderError(Exception('x')), startsWith('Nie udało się zapisać'));
      expect(SpecialOrder.dateKey(DateTime(2026, 1, 5)), '2026-01-05');
      // Nieznany wynik (limit czasu z Darta albo z SDK) nie może brzmieć jak
      // pewna porażka — zapis mógł dojść.
      final unknown = describeSpecialOrderError(TimeoutException('x'));
      expect(unknown, contains('Nie wiadomo, czy zapis doszedł'));
      expect(
        describeSpecialOrderError(FirebaseException(plugin: 'cloud_firestore', code: 'deadline-exceeded')),
        unknown,
      );
      expect(describeSpecialOrderError(const SpecialOrderRevokedException()), contains('odwołany'));
    });

    test('ponowione wydanie pod tym samym id nie tworzy drugiego rozkazu ani nie zmienia treści', () async {
      final id = service.newOrderId();
      expect(await service.issue(_order(number: '7'), id: id), id);
      // Ponowienie po „nie wiadomo, czy doszło" — nawet ze zmienioną treścią
      // zostaje to, co maszynista już mógł zobaczyć.
      expect(await service.issue(_order(number: '8'), id: id), id);
      final all = await service.watchIssuedOn('2026-11-29').first;
      expect(all, hasLength(1));
      expect(all.single.number, '7');
      expect(service.newOrderId(), isNot(id));
    });

    test('ponowione potwierdzenie nie nadpisuje pierwszego (nazwisko i godzina zostają)', () async {
      final id = await service.issue(_order());
      await service.acknowledge(id, receiverName: 'Kowalski', at: DateTime(2026, 11, 29, 14, 7));
      // Ponowienie po „nie wiadomo, czy doszło" — kończy się powodzeniem,
      // ale niczego nie zmienia.
      await service.acknowledge(id, receiverName: 'Kowalski', at: DateTime(2026, 11, 29, 14, 30));
      final order = (await service.get(id))!;
      expect(order.status, SpecialOrderStatus.acknowledged);
      expect(order.acknowledgedAt, DateTime(2026, 11, 29, 14, 7));
    });

    test('odwołanego rozkazu nie da się potwierdzić — osobny błąd, stan bez zmian', () async {
      final id = await service.issue(_order());
      await service.revoke(id, byUid: 'dysp1', byName: 'Nowak', at: DateTime(2026, 11, 29, 15, 0));
      await expectLater(
        service.acknowledge(id, receiverName: 'Kowalski', at: DateTime(2026, 11, 29, 15, 1)),
        throwsA(isA<SpecialOrderRevokedException>()),
      );
      final order = (await service.get(id))!;
      expect(order.status, SpecialOrderStatus.revoked);
      expect(order.acknowledgedAt, isNull);
    });

    test('ponowione odwołanie zostawia pierwszy podpis, godzinę i powód', () async {
      final id = await service.issue(_order());
      await service.revoke(id, byUid: 'dysp1', byName: 'Nowak', at: DateTime(2026, 11, 29, 15, 0), reason: 'pomyłka');
      await service.revoke(id, byUid: 'dysp2', byName: 'Inny', at: DateTime(2026, 11, 29, 15, 20), reason: 'drugi raz');
      final order = (await service.get(id))!;
      expect(order.revokedByUid, 'dysp1');
      expect(order.revokedAt, DateTime(2026, 11, 29, 15, 0));
      expect(order.revokeReason, 'pomyłka');
    });

    test('odwołać można też rozkaz już potwierdzony — potwierdzenie zostaje w treści', () async {
      final id = await service.issue(_order());
      await service.acknowledge(id, receiverName: 'Kowalski', at: DateTime(2026, 11, 29, 14, 7));
      await service.revoke(id, byUid: 'dysp1', byName: 'Nowak', at: DateTime(2026, 11, 29, 15, 0));
      final lines = specialOrderLines((await service.get(id))!);
      expect(lines, contains('Otrzymał: Kowalski, godz. 14:07'));
      expect(lines.last, 'ODWOŁANY: Nowak, godz. 15:00');
    });

    test('potwierdzenie i odwołanie nieistniejącego rozkazu zgłaszają „nie ma w bazie"', () async {
      Matcher notFound() => throwsA(isA<FirebaseException>().having((e) => e.code, 'code', 'not-found'));
      await expectLater(service.acknowledge('brak', receiverName: 'K', at: DateTime(2026)), notFound());
      await expectLater(service.revoke('brak', byUid: 'd', byName: 'N', at: DateTime(2026)), notFound());
      expect(await service.get('brak'), isNull);
    });

    test('lista z informacją o połączeniu niesie te same rozkazy co zwykła', () async {
      await service.issue(_order(number: '1', issuedAt: DateTime(2026, 11, 29, 9, 0)));
      await service.issue(_order(number: '2', issuedAt: DateTime(2026, 11, 29, 12, 0)));
      final mine = await service.watchSnapshotsForRecipient('masz1').first;
      expect(mine.orders.map((o) => o.number), ['2', '1']);
      expect(mine.fromCache, isFalse);
      final day = await service.watchSnapshotsIssuedOn('2026-11-29').first;
      expect(day.orders.map((o) => o.number), ['2', '1']);
      expect((await service.watchForRecipient('masz1').first).map((o) => o.number), ['2', '1']);
    });
  });

  group('kopia z potwierdzeniem', () {
    test('zmienia tylko pola potwierdzenia — treść i podpisy zostają co do znaku', () {
      final order = SpecialOrder(
        id: 'abc',
        kind: SpecialOrderKind.o,
        templateVersion: kSpecialOrderTemplateO.version,
        place: SpecialOrderPlace.stp,
        station: 'A-1',
        number: '12',
        trainLabel: '5/23',
        orderDate: '2026-11-29',
        clauses: [
          _o('o1f', const {}, [
            {'where': 'na szlaku A1–A2', 'from': '1,2', 'to': '1,9', 'speed': '20', 'reason': 'roboty'},
          ]),
          _o('o3a', {'train': '17', 'station': 'A3'}),
        ],
        issuedByUid: 'dysp1',
        issuedByName: 'Nowak',
        issuedAt: DateTime(2026, 11, 29, 14, 5),
        relayedByName: 'Zieliński',
        relayedAt: DateTime(2026, 11, 29, 14, 6),
        recipientUid: 'masz1',
        recipientName: 'Kowalski',
      );
      final copy = order.acknowledgedCopy(byName: 'Kowalski', at: DateTime(2026, 11, 29, 14, 7));
      expect(copy.id, 'abc');
      expect(copy.status, SpecialOrderStatus.acknowledged);
      expect(copy.acknowledgedByName, 'Kowalski');
      expect(copy.acknowledgedAt, DateTime(2026, 11, 29, 14, 7));

      Map<String, dynamic> withoutAck(Map<String, dynamic> m) =>
          {...m}..removeWhere((k, _) => const {'status', 'acknowledgedByName', 'acknowledgedAt'}.contains(k));
      expect(withoutAck(copy.toFirestore()), withoutAck(order.toFirestore()));
      // Cały dokument poza linią „Otrzymał" jest identyczny.
      final before = specialOrderLines(order);
      final after = specialOrderLines(copy);
      expect(after.length, before.length);
      for (var i = 0; i < before.length; i++) {
        if (before[i].startsWith('Otrzymał:')) {
          expect(after[i], 'Otrzymał: Kowalski, godz. 14:07');
        } else {
          expect(after[i], before[i]);
        }
      }
    });
  });
}
