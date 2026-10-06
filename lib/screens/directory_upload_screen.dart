import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/contact_file_parser.dart';
import '../models/contact.dart';
import '../providers/auth_provider.dart';
import '../providers/directory_provider.dart';

class DirectoryUploadScreen extends StatefulWidget {
  const DirectoryUploadScreen({super.key});

  @override
  State<DirectoryUploadScreen> createState() => _DirectoryUploadScreenState();
}

class _DirectoryUploadScreenState extends State<DirectoryUploadScreen> {
  List<Contact>? _parsedContacts;
  // Wiersze, które parser odrzucił — pokazujemy je PRZED przyciskiem
  // zastąpienia spisu, bo po zapisie te osoby po prostu znikają z aplikacji
  // i nikt się o tym nie dowie (patrz SkippedContactRow).
  List<SkippedContactRow> _skippedRows = const [];
  String? _fileName;
  String? _parseError;
  bool _isSaving = false;

  Future<void> _pickFile() async {
    setState(() {
      _parseError = null;
      _parsedContacts = null;
      _skippedRows = const [];
      _fileName = null;
    });

    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'csv'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;

    final file = result.files.first;
    final bytes = file.bytes;
    if (bytes == null) {
      setState(() => _parseError = 'Nie udało się odczytać pliku');
      return;
    }

    try {
      final ContactParseResult result;
      if (file.extension?.toLowerCase() == 'csv') {
        result = ContactFileParser.parseCsv(utf8.decode(bytes));
      } else {
        result = ContactFileParser.parseXlsx(bytes);
      }
      final contacts = result.contacts;
      if (contacts.isEmpty) {
        setState(() => _parseError =
            'Nie znaleziono kontaktów. Sprawdź układ kolumn: NAZWISKO, IMIĘ, Nr ew., Nr M-sty, Nr telefonu.');
        return;
      }
      setState(() {
        _parsedContacts = contacts;
        _skippedRows = result.skipped;
        _fileName = file.name;
      });
    } catch (e) {
      setState(() => _parseError = 'Błąd parsowania pliku: sprawdź format (.xlsx lub .csv). '
          'Uwaga: stary format .xls nie jest obsługiwany — zapisz plik jako .xlsx w Excelu.');
    }
  }

  Future<void> _save() async {
    final contacts = _parsedContacts;
    if (contacts == null) return;
    final auth = context.read<AuthProvider>();
    final directory = context.read<DirectoryProvider>();

    setState(() => _isSaving = true);
    final success = await directory.replaceContacts(
      contacts,
      updatedByUid: auth.appUser!.uid,
      sourceFileName: _fileName ?? 'nieznany plik',
    );
    setState(() => _isSaving = false);

    if (success && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Spis zaktualizowany (${contacts.length} kontaktów)')),
      );
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final directory = context.watch<DirectoryProvider>();
    final parsed = _parsedContacts;
    final currentCount = directory.contacts.length;
    final errorColor = Theme.of(context).colorScheme.error;

    return Scaffold(
      appBar: AppBar(title: const Text('Wgraj nowy spis telefonów')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Wybierz plik .xlsx lub .csv z kolumnami:\n'
            'NAZWISKO · IMIĘ · Nr ew. · Nr M-sty · Nr telefonu\n'
            '(pierwszy wiersz to nagłówek — dokładnie taki układ jak w dotychczasowym pliku).',
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _pickFile,
            icon: const Icon(Icons.folder_open),
            label: const Text('Wybierz plik'),
          ),
          if (_parseError != null) ...[
            const SizedBox(height: 16),
            Text(_parseError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          if (directory.errorMessage != null) ...[
            const SizedBox(height: 16),
            Text(directory.errorMessage!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          if (parsed != null) ...[
            const SizedBox(height: 24),
            Text(
              'Znaleziono ${parsed.length} kontaktów w pliku "$_fileName". '
              'Podgląd pierwszych 10:',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            ...parsed.take(10).map((c) => ListTile(
                  dense: true,
                  title: Text('${c.lastName} ${c.firstName}'),
                  subtitle: Text(
                    'Nr ew. ${c.evidenceNumber}'
                    '${c.driverNumber != null ? ' · Nr M-sty ${c.driverNumber}' : ''}'
                    '${c.driverStatus != null ? ' · ${c.driverStatus}' : ''}',
                  ),
                  trailing: Text(c.mobile),
                )),
            if (_skippedRows.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text(
                'Pominięto ${_skippedRows.length} wierszy — tych osób NIE będzie w nowym spisie:',
                style: TextStyle(fontWeight: FontWeight.w600, color: errorColor),
              ),
              const SizedBox(height: 4),
              ..._skippedRows.map((r) => ListTile(
                    dense: true,
                    leading: Icon(Icons.warning_amber, color: errorColor),
                    title: Text('Wiersz ${r.rowNumber}: ${r.label}'),
                    subtitle: Text(r.reason),
                  )),
              const Text(
                'Popraw te wiersze w pliku i wgraj go ponownie albo dodaj te osoby ręcznie po zapisie.',
                style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic),
              ),
            ],
            if (currentCount > parsed.length) ...[
              const SizedBox(height: 16),
              Text(
                'Uwaga: obecny spis ma $currentCount kontaktów, nowy plik tylko ${parsed.length} '
                '— ${currentCount - parsed.length} osób zniknie ze spisu.',
                style: TextStyle(fontWeight: FontWeight.w600, color: errorColor),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _isSaving ? null : _save,
              icon: const Icon(Icons.cloud_upload),
              label: Text(_isSaving
                  ? 'Zapisywanie...'
                  : 'Zastąp obecny spis (${parsed.length} kontaktów)'),
            ),
            const SizedBox(height: 8),
            const Text(
              'Uwaga: nowy plik całkowicie zastępuje poprzedni spis.',
              style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic),
            ),
          ],
        ],
      ),
    );
  }
}
