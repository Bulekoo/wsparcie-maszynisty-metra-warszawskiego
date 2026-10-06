import 'package:flutter_test/flutter_test.dart';

import 'package:maszynista_metra/models/contact.dart';
import 'package:maszynista_metra/providers/directory_provider.dart';
import 'package:maszynista_metra/utils/evidence_number.dart';

Contact _contact(String evidenceNumber, {String lastName = 'Kowalski'}) => Contact(
      lastName: lastName,
      firstName: 'Jan',
      evidenceNumber: evidenceNumber,
      mobile: '600100200',
    );

void main() {
  test('F060: normalizeEvidenceNumber sprowadza ręczny wpis do formatu z pliku (4 cyfry z zerami)', () {
    expect(normalizeEvidenceNumber('123'), '0123');
    expect(normalizeEvidenceNumber(' 0123 '), '0123');
    expect(normalizeEvidenceNumber('00123'), '0123');
    expect(normalizeEvidenceNumber('12345'), '12345', reason: 'dłuższe numery zostają jak w parserze');
    expect(normalizeEvidenceNumber('0000'), '0000');
    expect(normalizeEvidenceNumber('12a3'), '12a3', reason: 'nienumeryczne tylko przycinamy, nic nie zgadujemy');
    expect(normalizeEvidenceNumber(''), '');
  });

  test('F060: findByEvidenceNumber znajduje kontakt mimo różnicy w zerach wiodących', () {
    final provider = DirectoryProvider()..contacts = [_contact('0123')];

    expect(provider.findByEvidenceNumber('123'), isNotNull);
    expect(provider.findByEvidenceNumber('0123'), isNotNull);
    expect(provider.findByEvidenceNumber('1230'), isNull);
  });

  test('F060: addContact odrzuca duplikat różniący się tylko zerami wiodącymi', () async {
    final provider = DirectoryProvider()..contacts = [_contact('0123')];

    // Kontrola duplikatu odpala się przed zapisem do Firestore, więc test
    // nie dotyka sieci.
    final added = await provider.addContact(_contact('123', lastName: 'Nowak'), updatedByUid: 'admin');

    expect(added, isFalse);
    expect(provider.errorMessage, contains('już istnieje'));
  });
}
