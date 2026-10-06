import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:csv/csv.dart';
import 'package:excel/excel.dart' as xls;

import '../models/contact.dart';

/// Wiersz pliku, z którego nie dało się zbudować kontaktu. Parser nie może
/// go po cichu pominąć: wgranie pliku ZASTĘPUJE cały spis (patrz
/// DirectoryRepository.replaceContacts), więc osoba z takiego wiersza
/// znika z aplikacji — nie dopasuje się przy imporcie płachty, nie założy
/// jej się konta, nie znajdzie w wyszukiwarce. Administrator musi to
/// zobaczyć przed zastąpieniem spisu, nie po.
class SkippedContactRow {
  /// Numer wiersza w arkuszu (1 = nagłówek), tak jak widzi go Excel.
  final int rowNumber;

  /// Co dało się odczytać z wiersza (nazwisko i imię albo surowe komórki),
  /// żeby administrator wiedział, o kogo chodzi.
  final String label;
  final String reason;

  const SkippedContactRow({
    required this.rowNumber,
    required this.label,
    required this.reason,
  });
}

class ContactParseResult {
  final List<Contact> contacts;
  final List<SkippedContactRow> skipped;

  const ContactParseResult({required this.contacts, required this.skipped});
}

/// Parsuje spis telefonów z pliku .xlsx lub .csv. Oczekiwane kolumny (z
/// nagłówkiem w pierwszym wierszu): NAZWISKO, IMIĘ, Nr ew., Nr M-sty,
/// Nr telefonu — dokładnie układ pliku używanego przez operatora.
class ContactFileParser {
  // Opcjonalny prefiks kraju (+48 / 0048 / 48) — w pliku operatora zwykle
  // go nie ma, ale pojedyncze wpisy z nim trafiały się i cały wiersz
  // (czyli człowiek) wypadał ze spisu. Spis trzyma 9 cyfr bez prefiksu
  // (patrz Contact.mobile), więc prefiks tylko rozpoznajemy i odrzucamy.
  static final _mobileRe = RegExp(
    r'^\s*(?:\+\s?48|0048|48)?[-\s]?(\d{3}[-\s]?\d{3}[-\s]?\d{3})\s*(.*)$',
  );

  static ContactParseResult parseXlsx(List<int> bytes) {
    final excelFile = xls.Excel.decodeBytes(_normalizeXlsxBytes(bytes));
    final sheet = excelFile.tables[excelFile.tables.keys.first]!;
    final rows = sheet.rows
        .map((row) => row.map((cell) => cell?.value).toList())
        .toList();
    return _parseRows(rows);
  }

  /// Niektóre narzędzia (np. openpyxl/pandas) zapisują w
  /// `xl/_rels/workbook.xml.rels` ścieżki docelowe zaczynające się od "/xl/"
  /// zamiast względnych — pakiet `excel` tego nie obsługuje i wywala się na
  /// null-checku. Naprawiamy to przed parsowaniem, żeby pliki z takich
  /// narzędzi też dało się wgrać.
  static List<int> _normalizeXlsxBytes(List<int> bytes) {
    try {
      final archive = ZipDecoder().decodeBytes(bytes);
      var changed = false;
      for (final file in archive.files) {
        if (file.name == 'xl/_rels/workbook.xml.rels' && file.isFile) {
          final content = utf8.decode(file.content as List<int>);
          if (content.contains('Target="/xl/')) {
            final fixed = content.replaceAll('Target="/xl/', 'Target="');
            final newBytes = utf8.encode(fixed);
            archive.addFile(ArchiveFile(file.name, newBytes.length, newBytes));
            changed = true;
          }
        }
      }
      if (!changed) return bytes;
      return ZipEncoder().encode(archive) ?? bytes;
    } catch (_) {
      return bytes;
    }
  }

  static ContactParseResult parseCsv(String content) {
    final rows = const CsvDecoder().convert(content);
    return _parseRows(rows);
  }

  static ContactParseResult _parseRows(List<List<dynamic>> rows) {
    final contacts = <Contact>[];
    final skipped = <SkippedContactRow>[];
    for (var index = 1; index < rows.length; index++) {
      final row = rows[index];
      final rowNumber = index + 1;
      // Całkiem pusty wiersz (np. ogon arkusza) to nie jest pominięta osoba.
      if (row.every((cell) => _text(cell).trim().isEmpty)) continue;
      if (row.length < 5) {
        skipped.add(SkippedContactRow(
          rowNumber: rowNumber,
          label: _rawLabel(row),
          reason: 'za mało kolumn (${row.length} z 5)',
        ));
        continue;
      }
      final lastName = _text(row[0]).trim();
      final firstName = _text(row[1]).trim();
      if (lastName.isEmpty || firstName.isEmpty) {
        skipped.add(SkippedContactRow(
          rowNumber: rowNumber,
          label: _rawLabel(row),
          reason: 'brak nazwiska lub imienia',
        ));
        continue;
      }
      final label = '$lastName $firstName';

      final evidenceNumber = _padNumber(row[2], 4);
      if (evidenceNumber == null) {
        skipped.add(SkippedContactRow(
          rowNumber: rowNumber,
          label: label,
          reason: 'Nr ew. „${_text(row[2]).trim()}” nie jest liczbą',
        ));
        continue;
      }

      String? driverNumber;
      String? driverStatus;
      final driverNum = _numberOrNull(row[3]);
      // "000" w tej kolumnie oznacza kursanta bez jeszcze nadanego numeru
      // maszynisty — to sygnał sam w sobie (m.in. do kolorowania płachty),
      // więc zostawiamy go tak, jak jest w pliku źródłowym.
      if (driverNum != null) {
        driverNumber = driverNum.toString().padLeft(3, '0');
      } else {
        final text = _text(row[3]).trim();
        driverStatus = text.isEmpty ? null : text;
      }

      final phoneRaw = _text(row[4]);
      final match = _mobileRe.firstMatch(phoneRaw);
      if (match == null) {
        skipped.add(SkippedContactRow(
          rowNumber: rowNumber,
          label: label,
          reason: phoneRaw.trim().isEmpty
              ? 'brak numeru telefonu'
              : 'telefon „${phoneRaw.trim()}” nie jest 9-cyfrowym numerem',
        ));
        continue;
      }
      final mobile = match.group(1)!.replaceAll(RegExp(r'\D'), '');
      final secondary = match.group(2)?.trim();

      contacts.add(Contact(
        lastName: lastName,
        firstName: firstName,
        evidenceNumber: evidenceNumber,
        driverNumber: driverNumber,
        driverStatus: driverStatus,
        mobile: mobile,
        secondaryPhone: (secondary != null && secondary.isNotEmpty) ? secondary : null,
      ));
    }
    return ContactParseResult(contacts: contacts, skipped: skipped);
  }

  static String _rawLabel(List<dynamic> row) =>
      row.map((cell) => _text(cell).trim()).where((t) => t.isNotEmpty).join(' · ');

  static String _text(dynamic cell) {
    if (cell == null) return '';
    return cell.toString();
  }

  static int? _numberOrNull(dynamic cell) {
    if (cell is xls.IntCellValue) return cell.value;
    if (cell is xls.DoubleCellValue) return cell.value.round();
    if (cell is num) return cell.round();
    final text = _text(cell).trim();
    return int.tryParse(text);
  }

  static String? _padNumber(dynamic cell, int width) {
    final n = _numberOrNull(cell);
    if (n == null) return null;
    return n.toString().padLeft(width, '0');
  }
}
