import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:maszynista_metra/data/contact_file_parser.dart';

void main() {
  test('parsuje przykładowy spis telefonów (.xlsx) z rzeczywistym układem kolumn', () {
    final bytes = File('test/fixtures/spis_sample.xlsx').readAsBytesSync();
    final contacts = ContactFileParser.parseXlsx(bytes);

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
    final contacts = ContactFileParser.parseXlsx(bytes);

    expect(contacts, hasLength(3));
    expect(contacts.first.lastName, 'Adamczyk');
    expect(contacts.first.mobile, '661027032');
  });

  test('parsuje CSV z tym samym układem kolumn', () {
    const csv = 'NAZWISKO,IMIĘ,Nr ew.,Nr M-sty,Nr telefonu\n'
        'Kowalski,Jan,1234,111,600-100-200\n'
        'Nowak,Anna,5678,kursant od 01.01.2026,700 300 400\n';
    final contacts = ContactFileParser.parseCsv(csv);

    expect(contacts, hasLength(2));
    expect(contacts[0].mobile, '600100200');
    expect(contacts[0].driverNumber, '111');
    expect(contacts[1].driverStatus, 'kursant od 01.01.2026');
    expect(contacts[1].mobile, '700300400');
  });
}
