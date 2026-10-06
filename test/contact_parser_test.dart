import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:maszynista_metra/data/contact_file_parser.dart';

void main() {
  test('parsuje przykładowy spis telefonów (.xlsx) z rzeczywistym układem kolumn', () {
    final bytes = File('test/fixtures/spis_sample.xlsx').readAsBytesSync();
    final contacts = ContactFileParser.parseXlsx(bytes).contacts;

    expect(contacts, hasLength(12));

    final adamczyk = contacts.firstWhere((c) => c.lastName == 'Adamczyk');
    expect(adamczyk.firstName, 'Tadeusz');
    expect(adamczyk.evidenceNumber, '2849');
    expect(adamczyk.driverNumber, '170');
    expect(adamczyk.driverStatus, isNull);
    expect(adamczyk.mobile, '661027032');
    expect(adamczyk.secondaryPhone, isNull);

    // Wiersz z drugim numerem (stacjonarnym) po numerze komórkowym.
    final brodowski = contacts.firstWhere((c) => c.lastName.trim() == 'Brodowski');
    expect(brodowski.mobile, '510051609');
    expect(brodowski.secondaryPhone, isNotNull);

    // Kursant: brak numeru M-sty, w kolumnie jest status tekstowy.
    final kursant = contacts.firstWhere((c) => c.lastName == 'Brzeziński');
    expect(kursant.driverNumber, isNull);
    expect(kursant.driverStatus, contains('kursant'));
    expect(kursant.mobile, '500071847');

    for (final c in contacts) {
      expect(c.mobile, hasLength(9), reason: '${c.fullName} powinien mieć 9-cyfrowy numer');
      expect(c.evidenceNumber, hasLength(4));
    }
  });

  test('naprawia pliki z absolutną ścieżką docelową (np. z openpyxl/pandas)', () {
    final bytes = File('test/fixtures/spis_sample_openpyxl_quirk.xlsx').readAsBytesSync();
    final contacts = ContactFileParser.parseXlsx(bytes).contacts;

    expect(contacts, hasLength(3));
    expect(contacts.first.lastName, 'Adamczyk');
    expect(contacts.first.mobile, '661027032');
  });

  test('parsuje CSV z tym samym układem kolumn', () {
    const csv = 'NAZWISKO,IMIĘ,Nr ew.,Nr M-sty,Nr telefonu\n'
        'Kowalski,Jan,1234,111,600-100-200\n'
        'Nowak,Anna,5678,kursant od 01.01.2026,700 300 400\n';
    final contacts = ContactFileParser.parseCsv(csv).contacts;

    expect(contacts, hasLength(2));
    expect(contacts[0].mobile, '600100200');
    expect(contacts[0].driverNumber, '111');
    expect(contacts[1].driverStatus, 'kursant od 01.01.2026');
    expect(contacts[1].mobile, '700300400');
  });

  test('F061/F023: wiersze bez poprawnego telefonu lub Nr ew. trafiają na listę pominiętych, nie znikają po cichu', () {
    const csv = 'NAZWISKO,IMIĘ,Nr ew.,Nr M-sty,Nr telefonu\n'
        'Kowalski,Jan,1234,111,600-100-200\n'
        'Nowak,Anna,5678,112,\n'
        'Wiśniewski,Piotr,1234/A,113,600 100 201\n'
        'Zieliński,Adam,2222,114,brak\n'
        // Wiersz z samymi spacjami — CsvDecoder wycina całkiem puste linie
        // sam, więc tylko tak sprawdzimy, że pusty wiersz nie liczy się jako
        // pominięta osoba, a numeracja wierszy mimo to idzie dalej.
        ' , , , , \n'
        'Lis,Ewa,3333\n';
    final result = ContactFileParser.parseCsv(csv);

    expect(result.contacts.map((c) => c.lastName), ['Kowalski']);
    expect(result.skipped, hasLength(4), reason: 'całkiem pusty wiersz to nie pominięta osoba');

    final byRow = {for (final s in result.skipped) s.rowNumber: s};
    expect(byRow[3]!.label, 'Nowak Anna');
    expect(byRow[3]!.reason, contains('brak numeru telefonu'));
    expect(byRow[4]!.reason, contains('1234/A'));
    expect(byRow[5]!.reason, contains('brak'));
    expect(byRow[7]!.reason, contains('za mało kolumn'));
  });

  test('F061: telefon z prefiksem +48 / 0048 / 48 nie wyrzuca wiersza — spis trzyma 9 cyfr bez prefiksu', () {
    const csv = 'NAZWISKO,IMIĘ,Nr ew.,Nr M-sty,Nr telefonu\n'
        'Kowalski,Jan,1234,111,+48 600 100 200\n'
        'Nowak,Anna,5678,112,0048600100201\n'
        'Lis,Ewa,3333,113,48-600-100-202 22 123 45 67\n';
    final result = ContactFileParser.parseCsv(csv);

    expect(result.skipped, isEmpty);
    expect(result.contacts.map((c) => c.mobile), ['600100200', '600100201', '600100202']);
    expect(result.contacts[2].secondaryPhone, '22 123 45 67');
  });
}
