import '../models/contact.dart';

/// Generuje plik vCard 3.0 (.vcf) ze wszystkimi kontaktami — otwarcie takiego
/// pliku na telefonie dodaje numery do listy kontaktów.
class VCardExport {
  static String generate(List<Contact> contacts, {String groupLabel = 'Metro'}) {
    final buffer = StringBuffer();
    for (final c in contacts) {
      buffer.writeln('BEGIN:VCARD');
      buffer.writeln('VERSION:3.0');
      buffer.writeln('N:${_escape(c.lastName)};${_escape(c.firstName)};;;');
      buffer.writeln('FN:${_escape(c.firstName)} ${_escape(c.lastName)} ($groupLabel)');
      buffer.writeln('TEL;TYPE=CELL:+48${c.mobile}');
      final note = [
        'Nr ew. ${c.evidenceNumber}',
        if (c.driverNumber != null) 'Nr M-sty ${c.driverNumber}',
        if (c.driverStatus != null) c.driverStatus!,
      ].join(', ');
      buffer.writeln('NOTE:${_escape(note)}');
      buffer.writeln('ORG:$groupLabel');
      buffer.writeln('END:VCARD');
    }
    return buffer.toString();
  }

  static String _escape(String value) =>
      value.replaceAll(',', r'\,').replaceAll(';', r'\;').replaceAll('\n', r'\n');
}
