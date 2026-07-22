import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:csv/csv.dart';
import 'package:excel/excel.dart' as xls;

import '../models/contact.dart';

/// Parsuje spis telefonów z pliku .xlsx lub .csv. Oczekiwane kolumny (z
/// nagłówkiem w pierwszym wierszu): NAZWISKO, IMIĘ, Nr ew., Nr M-sty,
/// Nr telefonu — dokładnie układ pliku używanego przez operatora.
class ContactFileParser {
  static final _mobileRe = RegExp(r'^\s*(\d{3}[-\s]?\d{3}[-\s]?\d{3})\s*(.*)$');

  static List<Contact> parseXlsx(List<int> bytes) {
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

  static List<Contact> parseCsv(String content) {
    final rows = const CsvDecoder().convert(content);
    return _parseRows(rows);
  }

  static List<Contact> _parseRows(List<List<dynamic>> rows) {
    final contacts = <Contact>[];
    for (final row in rows.skip(1)) {
      if (row.length < 5) continue;
      final lastName = _text(row[0]).trim();
      final firstName = _text(row[1]).trim();
      if (lastName.isEmpty || firstName.isEmpty) continue;

      final evidenceNumber = _padNumber(row[2], 4);
      if (evidenceNumber == null) continue;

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
      if (match == null) continue;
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
    return contacts;
  }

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
