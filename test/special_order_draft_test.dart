import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/crew_roster.dart';
import 'package:maszynista_metra/models/shift.dart';
import 'package:maszynista_metra/models/special_order.dart';
import 'package:maszynista_metra/models/special_order_template.dart';
import 'package:maszynista_metra/models/staff_position.dart';
import 'package:maszynista_metra/widgets/special_order_form/order_field_input.dart';
import 'package:maszynista_metra/widgets/special_order_form/special_order_draft.dart';

Shift _shift(
  String id, {
  String line = 'M1',
  String? obieg,
  String? train,
  String uid = 'u',
  String driver = 'Kowalski',
  String? serviceNumber,
  StaffPosition role = StaffPosition.maszynista,
  ShiftStatus status = ShiftStatus.active,
}) =>
    Shift(
      id: id,
      uid: uid,
      driverName: driver,
      role: role,
      lineId: 1,
      lineName: line,
      obiegNumber: obieg,
      trainNumber: train,
      serviceNumber: serviceNumber,
      status: status,
      startedAt: DateTime(2026, 11, 29, 5, 40),
    );

/// Kompletny rozkaz S: adresat, pociąg, numer i jeden punkt z polem.
SpecialOrderDraft _completeS() => SpecialOrderDraft(place: SpecialOrderPlace.m1)
  ..number = '7'
  ..trainLabel = '5/23'
  ..recipientUid = 'masz1'
  ..recipientName = 'Jan Kowalski'
  ..setSelected('s1a', true)
  ..setValue('s1a', 'semafor', 'ky22');

final _now = DateTime(2026, 11, 29, 14, 5);

void main() {
  group('pociąg i adresat ze służby', () {
    test('„dla pociągu" ma format płachty obieg/pociąg; brakującą część pomija', () {
      expect(shiftTrainLabel(_shift('a', obieg: '5', train: '23')), '5/23');
      expect(shiftTrainLabel(_shift('a', obieg: ' 05 ', train: ' 082 ')), '05/082');
      expect(shiftTrainLabel(_shift('a', train: '23')), '23');
      expect(shiftTrainLabel(_shift('a', obieg: '5')), '5');
      expect(shiftTrainLabel(_shift('a')), '');
    });

    test('lista adresatów: tylko trwające służby za nastawnikiem z wybranej linii', () {
      final shifts = [
        _shift('m1-12', obieg: '12', train: '40'),
        _shift('m1-5', obieg: '5', train: '23'),
        _shift('m2-3', line: 'M2', obieg: '3', train: '7'),
        // Instruktor pełniący swoją funkcję ma aktywną służbę, ale niczego
        // nie prowadzi — rozkazu dla pociągu nie dostaje.
        _shift('instr', role: StaffPosition.instruktor, driver: 'Instruktor'),
        _shift('ended', obieg: '1', train: '1', status: ShiftStatus.ended),
        // Służba bez uid nie ma do kogo trafić.
        _shift('nouid', obieg: '2', train: '2', uid: ''),
      ];
      expect(shiftsForOrderPlace(shifts, SpecialOrderPlace.m1).map((s) => s.id), ['m1-5', 'm1-12']);
      expect(shiftsForOrderPlace(shifts, SpecialOrderPlace.m2).map((s) => s.id), ['m2-3']);
      // STP nie zawęża do linii.
      expect(shiftsForOrderPlace(shifts, SpecialOrderPlace.stp).map((s) => s.id), ['m2-3', 'm1-5', 'm1-12']);
      expect(shiftsForOrderPlace(const [], SpecialOrderPlace.m1), isEmpty);
    });

    test('starszy maszynista też jest adresatem', () {
      final shifts = [_shift('st', role: StaffPosition.starszyMaszynista, obieg: '1', train: '1')];
      expect(shiftsForOrderPlace(shifts, SpecialOrderPlace.m1), hasLength(1));
    });
  });

  group('godzina „Przekazał"', () {
    test('przyjmuje GG:MM, GG.MM i GGMM; resztę odrzuca', () {
      final day = DateTime(2026, 11, 29, 14, 5);
      expect(parseOrderTime('14:06', day), DateTime(2026, 11, 29, 14, 6));
      expect(parseOrderTime(' 9.05 ', day), DateTime(2026, 11, 29, 9, 5));
      expect(parseOrderTime('1406', day), DateTime(2026, 11, 29, 14, 6));
      for (final bad in ['', '14', '24:00', '12:60', '14:6', 'abc', '14:06:10']) {
        expect(parseOrderTime(bad, day), isNull, reason: bad);
      }
    });

    test('trzy cyfry bez separatora są niejednoznaczne (1:46 czy 14:06?) — odrzucone', () {
      expect(parseOrderTime('146', DateTime(2026, 11, 29, 14, 5)), isNull);
      expect(normalizeOrderTime('146'), isNull);
    });

    test('tuż po północy godzina sprzed północy należy do wczoraj', () {
      expect(parseOrderTime('23:58', DateTime(2026, 11, 30, 0, 2)), DateTime(2026, 11, 29, 23, 58));
    });
  });

  group('klawiatura i zapis pól', () {
    test('wielkie litery dokładnie tam, gdzie zamienia je jądro', () {
      for (final type in OrderFieldType.values) {
        final input = orderFieldInputFor(type);
        expect(input.upperCase, normalizeOrderFieldValue(type, 'a') == 'A', reason: type.name);
        expect(input.formatters.any((f) => f is UpperCaseTextFormatter), input.upperCase, reason: type.name);
      }
    });

    test('minuty i prędkość — klawiatura numeryczna; godzina — klawiatura daty; tekst — wiele linii', () {
      expect(orderFieldInputFor(OrderFieldType.minutes).keyboard, TextInputType.number);
      expect(orderFieldInputFor(OrderFieldType.speed).keyboard, TextInputType.number);
      expect(orderFieldInputFor(OrderFieldType.time).keyboard, TextInputType.datetime);
      expect(orderFieldInputFor(OrderFieldType.text).multiline, isTrue);
      // Oznaczenia mieszają litery z cyframi (KY22, B1) — zwykła klawiatura.
      expect(orderFieldInputFor(OrderFieldType.semaphore).keyboard, TextInputType.text);
      expect(orderFieldInputFor(OrderFieldType.track).keyboard, TextInputType.text);
    });

    test('formatter zamienia na wielkie litery, nie ruszając kursora', () {
      const typed = TextEditingValue(text: 'ky22', selection: TextSelection.collapsed(offset: 4));
      final out = const UpperCaseTextFormatter().formatEditUpdate(TextEditingValue.empty, typed);
      expect(out.text, 'KY22');
      expect(out.selection, typed.selection);
    });
  });

  group('walidacja przed wydaniem', () {
    test('pusty formularz: brak miejsca, numeru, adresata, pociągu i treści', () {
      final problems = SpecialOrderDraft().validate();
      expect(problems.isEmpty, isFalse);
      expect(problems.place, isNotNull);
      expect(problems.number, isNotNull);
      expect(problems.recipient, isNotNull);
      expect(problems.trainLabel, isNotNull);
      expect(problems.content, 'Zaznacz co najmniej jeden punkt rozkazu');
      expect(problems.summary, hasLength(5));
    });

    test('nowy formularz NIE ma domyślnego miejsca: bez wyboru M1/M2/STP rozkaz nie przejdzie', () {
      final draft = _completeS()..place = null;
      expect(SpecialOrderDraft().place, isNull);
      expect(draft.validate().place, 'Wybierz oznaczenie miejsca: M1, M2 albo STP');
      expect(draft.validate().isEmpty, isFalse);
      // Podgląd bez miejsca nie zgaduje nagłówka; wydanie bez niego jest błędem.
      expect(draft.preview(issuedByName: 'A', now: _now), isNull);
      expect(() => draft.build(issuedByUid: 'd', issuedByName: 'D', now: _now), throwsStateError);
      draft.place = SpecialOrderPlace.m2;
      expect(draft.validate().isEmpty, isTrue);
      expect(draft.build(issuedByUid: 'd', issuedByName: 'D', now: _now).place, SpecialOrderPlace.m2);
    });

    test('adresat bez nazwiska maszynisty: błąd walidacji zamiast „Otrzymał:  —"', () {
      final draft = _completeS()..setRecipient(_shift('bez', uid: 'masz7', driver: '  '));
      final problems = draft.validate();
      expect(problems.recipient, contains('nie ma nazwiska maszynisty'));
      expect(problems.isEmpty, isFalse);
    });

    test('kompletny rozkaz nie ma uwag', () {
      expect(_completeS().validate().isEmpty, isTrue);
    });

    test('rozkaz bez adresata nie przejdzie, choćby reszta była kompletna', () {
      final draft = _completeS()..clearRecipient();
      final problems = draft.validate();
      expect(problems.recipient, isNotNull);
      expect(problems.isEmpty, isFalse);
    });

    test('zaznaczony punkt z pustym polem: braki z jądra, po etykiecie pola', () {
      final draft = _completeS()
        ..setSelected('s3a', true)
        ..setValue('s3a', 'semafor', 'KY22');
      final problems = draft.validate();
      expect(problems.missingByClause, {
        's3a': ['Stacja'],
      });
      expect(problems.summary.single, contains('brakuje: Stacja'));
      expect(problems.summary.single, startsWith('pkt 3 „zatrzymać się przed następnym'));
      // Same spacje to nadal puste pole.
      draft.setValue('s3a', 'stacja', '   ');
      expect(draft.validate().missingByClause.keys, ['s3a']);
      draft.setValue('s3a', 'stacja', 'a1');
      expect(draft.validate().isEmpty, isTrue);
    });

    test('odznaczony punkt nie blokuje, nawet gdy ma puste pola', () {
      final draft = _completeS()
        ..setSelected('s3a', true)
        ..setSelected('s3a', false);
      expect(draft.validate().isEmpty, isTrue);
    });

    test('punkt z tabelą: po zaznaczeniu ma pierwszy wiersz; pusty wiersz i brak wierszy blokują', () {
      final draft = SpecialOrderDraft(kind: SpecialOrderKind.o, place: SpecialOrderPlace.m1)
        ..number = '1'
        ..trainLabel = '5/23'
        ..recipientUid = 'masz1'
        ..recipientName = 'Kowalski'
        ..setSelected('o1f', true);
      final row = draft.rowsOf('o1f').single;
      expect(draft.validate().missingByClause['o1f'], hasLength(5));

      for (final e in {'miejsce': 'na szlaku A7–A8', 'od': '5,1', 'do': '5,4', 'powod': 'szyna'}.entries) {
        draft.setCell('o1f', row.id, e.key, e.value);
      }
      expect(draft.validate().missingByClause['o1f'], ['Do km/h (wiersz 1)']);
      draft.setCell('o1f', row.id, 'predkosc', '30');
      expect(draft.validate().isEmpty, isTrue);

      draft.removeRow('o1f', row.id);
      expect(draft.validate().missingByClause['o1f'], ['co najmniej jeden wiersz tabeli']);
    });

    test('„Przekazał": godzina bez nazwiska albo w złym formacie blokuje; samo nazwisko wystarcza', () {
      final draft = _completeS()..relayedTime = '14:06';
      expect(draft.validate().relayed, 'Podaj nazwisko przekazującego albo usuń godzinę');
      draft.relayedByName = 'Wiśniewski';
      expect(draft.validate().isEmpty, isTrue);
      draft.relayedTime = '25:00';
      expect(draft.validate().relayed, 'Godzina przekazania w formacie GG:MM');
      draft.relayedTime = '';
      expect(draft.validate().isEmpty, isTrue);
    });
  });

  group('godzina w treści rozkazu (pole typu godzina)', () {
    SpecialOrderDraft withHour(String hour) => SpecialOrderDraft(kind: SpecialOrderKind.o, place: SpecialOrderPlace.m1)
      ..number = '1'
      ..trainLabel = '5/23'
      ..recipientUid = 'masz1'
      ..recipientName = 'Kowalski'
      ..setSelected('o2a', true)
      ..setValue('o2a', 'szlak', 'a7a8')
      ..setValue('o2a', 'km', '5,1')
      ..setValue('o2a', 'minuty', '5')
      ..setValue('o2a', 'godzina', hour)
      ..setValue('o2a', 'dalej', 'na widoczność');

    test('ten sam parser co „Przekazał": wpisy niejednoznaczne i niepoprawne blokują wydanie', () {
      for (final bad in ['25:99', '1', '14.6', '146', '24:00', 'za 5 min']) {
        final problems = withHour(bad).validate();
        expect(problems.invalidByClause['o2a'], ['Do godziny'], reason: bad);
        expect(problems.summary.single, contains('godzina w formacie GG:MM: Do godziny'), reason: bad);
      }
    });

    test('poprawna godzina trafia na rozkaz jako GG:MM, niezależnie od zapisu', () {
      for (final good in ['14:06', '14.06', '1406', ' 9:05 ']) {
        final draft = withHour(good);
        expect(draft.validate().isEmpty, isTrue, reason: good);
        final text = draft.build(issuedByUid: 'd', issuedByName: 'D', now: _now).clauses.single.text;
        expect(text, contains('do godziny ${normalizeOrderTime(good)} '), reason: good);
      }
      expect(normalizeOrderTime(' 9:05 '), '09:05');
      expect(normalizeOrderTime('1406'), '14:06');
    });
  });

  group('bieżący numer pociągu i lista adresatów', () {
    CrewRoster roster(Map<String, String> byServiceNumber) => CrewRoster(
          line: 'M1',
          date: '2026-11-29',
          teams: [
            for (final (i, e) in byServiceNumber.entries.indexed)
              CrewTeam(
                id: 'T$i',
                obiegAndTrain: e.value,
                shift1: ShiftAssignment(machinistName: 'x', machinistEvidenceNumber: e.key),
              ),
          ],
        );

    test('numer z żywej płachty po numerze służbowym, nie zamrożony przy rozpoczęciu służby', () {
      final shift = _shift('a', obieg: '5', train: '23', serviceNumber: '1234');
      // Instruktor przepisał drużynę na pociąg 024.
      expect(resolveShiftTrain(shift, roster({'1234': '05024'})), (label: '05/024', fromRoster: true));
      // Brak płachty albo brak dopasowania — numer z rozpoczęcia, oznaczony.
      expect(resolveShiftTrain(shift, null), (label: '5/23', fromRoster: false));
      expect(resolveShiftTrain(shift, roster({'9999': '07031'})), (label: '5/23', fromRoster: false));
      expect(resolveShiftTrain(_shift('b', obieg: '5', train: '23'), roster({'1234': '05024'})).fromRoster, isFalse);
      expect(shiftRosterDate(shift), '2026-11-29');
    });

    test('dwie służby z tą samą etykietą: obie wiedzą o sobie; służba bez nazwiska nie jest adresatem', () {
      final shifts = [
        _shift('a', uid: 'u1', driver: 'Kowalski', obieg: '5', train: '23', serviceNumber: '1'),
        // Ta sama etykieta po zmianie na płachcie (stary numer z rozpoczęcia).
        _shift('b', uid: 'u2', driver: 'Zielińska', obieg: '8', train: '31', serviceNumber: '2'),
        _shift('c', uid: 'u3', driver: '', obieg: '9', train: '40'),
      ];
      final candidates = orderRecipientCandidates(
        shifts,
        SpecialOrderPlace.m1,
        rosterOf: (_) => roster({'1': '05023', '2': '05023'}),
      );
      final byId = {for (final c in candidates) c.shift.id: c};
      expect(byId['a']!.trainLabel, '05/023');
      expect(byId['a']!.sameLabelDrivers, ['Zielińska']);
      expect(byId['b']!.sameLabelDrivers, ['Kowalski']);
      expect(byId['c']!.hasDuplicateLabel, isFalse);
      expect(byId['c']!.trainFromRoster, isFalse);
      expect(byId['c']!.hasDriverName, isFalse);
    });

    test('kod bez numeru pociągu albo z obiegiem „XX" to brak dopasowania — jak u maszynisty', () {
      final shift = _shift('a', obieg: '5', train: '23', serviceNumber: '1234');
      // Maszynista przy takim kodzie widzi numer z rozpoczęcia służby
      // (ShiftProvider.currentTrainNumber) — dyspozytor też, z dopiskiem.
      expect(resolveShiftTrain(shift, roster({'1234': '05'})), (label: '5/23', fromRoster: false));
      expect(resolveShiftTrain(shift, roster({'1234': 'XX023'})), (label: '5/23', fromRoster: false));
      expect(resolveShiftTrain(shift, roster({'1234': 'xx023'})), (label: '5/23', fromRoster: false));
    });

    test('ta sama etykieta zapisana z zerami i bez („05/023" i „5/23") też jest powtórzeniem', () {
      final shifts = [
        _shift('a', uid: 'u1', driver: 'Kowalski', obieg: '5', train: '23', serviceNumber: '1'),
        // Bez dopasowania na płachcie — numer z rozpoczęcia służby, bez zer.
        _shift('b', uid: 'u2', driver: 'Zielińska', obieg: '5', train: '23'),
      ];
      final candidates = orderRecipientCandidates(
        shifts,
        SpecialOrderPlace.m1,
        rosterOf: (_) => roster({'1': '05023'}),
      );
      final byId = {for (final c in candidates) c.shift.id: c};
      expect(byId['a']!.trainLabel, '05/023');
      expect(byId['b']!.trainLabel, '5/23');
      expect(byId['a']!.sameLabelDrivers, ['Zielińska']);
      expect(byId['b']!.sameLabelDrivers, ['Kowalski']);
    });
  });

  group('rozkaz z formularza', () {
    test('punkty w kolejności wzoru, nie zaznaczania; wartości znormalizowane jak w jądrze', () {
      final draft = SpecialOrderDraft(place: SpecialOrderPlace.m1)
        ..station = ' a7 '
        ..number = ' 7 '
        ..trainLabel = ' 5/23 '
        ..recipientUid = 'masz1'
        ..recipientName = 'Jan Kowalski'
        ..relayedByName = ' Wiśniewski '
        ..relayedTime = '14:06'
        ..setSelected('s3b', true)
        ..setValue('s3b', 'stacja', 'a11')
        ..setSelected('s1a', true)
        ..setValue('s1a', 'semafor', 'ky22');
      final order = draft.build(issuedByUid: 'dysp1', issuedByName: 'Anna Nowak', now: _now);

      expect(specialOrderLines(order), [
        'ROZKAZ SZCZEGÓLNY „S" nr 7',
        'M1, stacja A7',
        'dla pociągu 5/23, dnia 29.11.2026',
        '',
        '1. Zezwalam:',
        '  • przejechać obok wskazującego sygnał „STÓJ" (wątpliwy) semafora KY22',
        '3. Nakazuję:',
        '  • zatrzymać się przy peronie stacji metra A11',
        '',
        'Wydał: Anna Nowak, godz. 14:05',
        'Przekazał: Wiśniewski, godz. 14:06',
        'Otrzymał: Jan Kowalski — czeka na potwierdzenie',
      ]);
      expect(order.issuedByUid, 'dysp1');
      expect(order.recipientUid, 'masz1');
      expect(order.orderDate, '2026-11-29');
      expect(order.issuedAt, _now);
      expect(order.status, SpecialOrderStatus.issued);
      expect(order.templateVersion, kSpecialOrderTemplateS.version);
      expect(order.clauses.map((c) => c.templateId), ['s1a', 's3b']);
      // Dokładnie to samo, co złożyłoby jądro z tych wartości.
      expect(
        order.clauses.first.text,
        SpecialOrderClause.fromTemplate(kSpecialOrderTemplateS, 's1a', values: {'semafor': 'ky22'}).text,
      );
    });

    test('każdy punkt obu wzorów da się złożyć z formularza i daje tekst jądra', () {
      for (final template in [kSpecialOrderTemplateS, kSpecialOrderTemplateO]) {
        for (final clause in template.allClauses) {
          final draft = SpecialOrderDraft(kind: template.kind, place: SpecialOrderPlace.m1)
            ..setSelected(clause.id, true);
          // Pole typu godzina musi być godziną — reszta dowolnym tekstem.
          final values = {
            for (final f in clause.fields) f.key: f.type == OrderFieldType.time ? '14:06' : 'x${f.key}',
          };
          values.forEach((k, v) => draft.setValue(clause.id, k, v));
          final rows = <Map<String, String>>[];
          final table = clause.table;
          if (table != null) {
            final row = draft.rowsOf(clause.id).single;
            rows.add({for (final c in table.columns) c.key: 'y${c.key}'});
            rows.single.forEach((k, v) => draft.setCell(clause.id, row.id, k, v));
          }
          final built = draft.build(issuedByUid: 'd', issuedByName: 'D', now: _now).clauses.single;
          final expected = SpecialOrderClause.fromTemplate(template, clause.id, values: values, rows: rows);
          expect(built.text, expected.text, reason: clause.id);
          expect(built.sectionTitle, expected.sectionTitle, reason: clause.id);
          expect(draft.missingIn(clause), isEmpty, reason: clause.id);
        }
      }
    });

    test('podgląd kompletnego formularza ma tę samą treść, co wydany rozkaz', () {
      final draft = _completeS();
      final preview = draft.preview(issuedByName: 'Anna Nowak', now: _now)!;
      final built = draft.build(issuedByUid: 'dysp1', issuedByName: 'Anna Nowak', now: _now);
      expect(specialOrderLines(preview), specialOrderLines(built));
    });

    test('podgląd niekompletnego formularza wykropkowuje puste miejsca zamiast je ukrywać', () {
      final draft = SpecialOrderDraft(place: SpecialOrderPlace.m1)..setSelected('s3a', true);
      final lines = specialOrderLines(draft.preview(issuedByName: 'Anna Nowak', now: _now)!);
      expect(lines.first, 'ROZKAZ SZCZEGÓLNY „S" nr …');
      expect(lines, contains('dla pociągu …, dnia 29.11.2026'));
      expect(lines, contains('  • zatrzymać się przed następnym w kierunku jazdy semaforem … na stacji …'));
      expect(lines.last, 'Otrzymał: … — czeka na potwierdzenie');
    });

    test('przełączenie rodzaju nie miesza punktów i nie kasuje wpisanej treści', () {
      final draft = _completeS();
      draft.kind = SpecialOrderKind.o;
      expect(draft.selectedClauses, isEmpty);
      expect(draft.hasContent, isFalse);
      draft.setSelected('o1c', true);
      expect(draft.build(issuedByUid: 'd', issuedByName: 'D', now: _now).clauses.map((c) => c.templateId), ['o1c']);
      draft.kind = SpecialOrderKind.s;
      expect(draft.selectedClauses.map((c) => c.id), ['s1a']);
      expect(draft.valueOf('s1a', 'semafor'), 'ky22');
    });

    test('usunięcie środkowego wiersza tabeli zostawia pozostałe przy swoich wartościach', () {
      final draft = SpecialOrderDraft(kind: SpecialOrderKind.o)..setSelected('o1f', true);
      final first = draft.rowsOf('o1f').single;
      final second = draft.addRow('o1f');
      final third = draft.addRow('o1f');
      draft
        ..setCell('o1f', first.id, 'miejsce', 'pierwszy')
        ..setCell('o1f', second.id, 'miejsce', 'drugi')
        ..setCell('o1f', third.id, 'miejsce', 'trzeci')
        ..removeRow('o1f', second.id);
      expect(draft.rowsOf('o1f').map((r) => r.values['miejsce']), ['pierwszy', 'trzeci']);
      expect(draft.rowsOf('o1f').map((r) => r.id), [first.id, third.id]);
    });
  });

  group('„Wydaj taki sam innemu pociągowi"', () {
    SpecialOrder source() => SpecialOrder(
          id: 'src',
          kind: SpecialOrderKind.o,
          templateVersion: kSpecialOrderTemplateO.version,
          place: SpecialOrderPlace.m2,
          station: 'C9',
          number: '4',
          trainLabel: '5/23',
          orderDate: '2026-11-29',
          clauses: [
            SpecialOrderClause.fromTemplate(kSpecialOrderTemplateO, 'o1f', rows: [
              {'miejsce': 'na szlaku C9–C10', 'od': '5,1', 'do': '5,4', 'predkosc': '30', 'powod': 'szyna'},
              {'miejsce': 'na stacji metra C11', 'od': '8,0', 'do': '8,1', 'predkosc': '15', 'powod': 'prace'},
            ]),
            SpecialOrderClause.fromTemplate(kSpecialOrderTemplateO, 'o3a', values: {'pociag': '12', 'stacja': 'C9'}),
          ],
          issuedByUid: 'dysp1',
          issuedByName: 'Nowak',
          issuedAt: DateTime(2026, 11, 29, 13, 0),
          relayedByName: 'Wiśniewski',
          relayedAt: DateTime(2026, 11, 29, 13, 1),
          recipientUid: 'masz1',
          recipientName: 'Kowalski',
        );

    test('przenosi treść i miejsce; numer, pociąg, adresat i „Przekazał" zostają puste', () {
      final draft = SpecialOrderDraft.copyOf(source());
      expect(draft.kind, SpecialOrderKind.o);
      expect(draft.place, SpecialOrderPlace.m2);
      expect(draft.station, 'C9');
      expect(draft.number, '');
      expect(draft.trainLabel, '');
      expect(draft.recipientUid, '');
      expect(draft.recipientName, '');
      expect(draft.relayedByName, '');
      expect(draft.notCopied, isEmpty);
      expect(draft.templateChangedSinceSource, isFalse);
      // Bez adresata nie da się wydać — kopia nie dziedziczy cudzego.
      expect(draft.validate().recipient, isNotNull);

      draft
        ..number = '5'
        ..trainLabel = '8/31'
        ..recipientUid = 'masz2'
        ..recipientName = 'Zieliński';
      final copy = draft.build(issuedByUid: 'dysp1', issuedByName: 'Nowak', now: _now);
      expect(copy.clauses.map((c) => c.text), source().clauses.map((c) => c.text));
      expect(copy.clauses.first.rows, hasLength(2));
      expect(copy.recipientUid, 'masz2');
      expect(copy.relayedAt, isNull);
    });

    test('punkt, którego nie ma już we wzorze, jest zgłaszany, a nie przenoszony po cichu', () {
      final base = source();
      final withUnknown = SpecialOrder.fromFirestore('src', {
        ...base.toFirestore(),
        'templateVersion': 0,
        'clauses': [
          ...base.clauses.map((c) => c.toMap()),
          {'templateId': 'o9z', 'sectionTitle': '9.', 'text': 'punkt ze starego wzoru'},
        ],
      });
      final draft = SpecialOrderDraft.copyOf(withUnknown);
      expect(draft.notCopied, ['punkt ze starego wzoru']);
      expect(draft.templateChangedSinceSource, isTrue);
      expect(draft.selectedClauses.map((c) => c.id), ['o1f', 'o3a']);
    });
  });
}
