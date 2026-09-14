import 'dart:convert';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../data/repositories/directory_repository.dart';
import '../models/contact.dart';
import '../models/crew_roster.dart' show isInstructorTeamId, teamIdForArabicNumber;
import '../models/monthly_schedule.dart';
import '../services/monthly_schedule_sync_service.dart';
import '../utils/contact_name_matching.dart';

const _contentTypesByExtension = {
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
};

/// Rekonwersja mapy zwróconej przez Cloud Function (klucze/wartości bywają
/// typu Object? po stronie web) na Map ze String-owymi kluczami — tak samo
/// jak w roster_photo_import_screen.dart.
Map<String, dynamic> _asStringMap(dynamic v) {
  if (v is Map) return v.map((key, value) => MapEntry(key.toString(), _asValue(value)));
  return const {};
}

dynamic _asValue(dynamic v) {
  if (v is Map) return _asStringMap(v);
  if (v is List) return v.map(_asValue).toList();
  return v;
}

final _teamNumberInLabel = RegExp(r'dru[żz]yn[ae]\D*(\d+)', caseSensitive: false);

// Ten sam rdzeń wzorca co isInstructorTeamId (crew_roster.dart), tylko jako
// wyszukiwanie tokenu GDZIEKOLWIEK w etykiecie (z granicami słowa) zamiast
// dopasowania całego ciągu — bo etykieta sekcji ma dookoła inny tekst (np.
// "Linia 1 - M1", "Linia 1 - MI"), którego separator bywa różny (myślnik,
// dwukropek, sama spacja).
final _instructorTokenSearch = RegExp(r'\bM\s*(?:\d+|I{1,2})\b', caseSensitive: false);

/// Czy etykieta sekcji zawiera gdzieś token wyglądający jak drużyna
/// instruktorów (np. "M1", "MI", "M I") — najpierw znajduje kandydata
/// (patrz [_instructorTokenSearch]), potem potwierdza go przez
/// [isInstructorTeamId] (ta sama reguła co przy imporcie płachty dnia), żeby
/// nie trzymać dwóch rozjeżdżających się definicji "wygląda jak M1".
bool _hasInstructorToken(String rawLabel) {
  final match = _instructorTokenSearch.firstMatch(rawLabel);
  return match != null && isInstructorTeamId(match.group(0)!);
}

/// Numer ewidencyjny bywa dopisany do nazwiska na zdjęciu (np. "Baran
/// 03214") — odcinamy go z wyświetlanej nazwy, żeby dopasowanie po
/// nazwisku (patrz _normalizeName w _save) nie gubiło już istniejących
/// wierszy tylko dlatego, że przy imporcie doszedł numer.
final _trailingNumber = RegExp(r'\s+\d{3,6}$');

String _stripTrailingNumber(String name) => name.replaceAll(_trailingNumber, '').trim();

/// Dopasowuje odczytane nazwisko do spisu telefonów (patrz
/// contact_name_matching.dart — ta sama logika co przy imporcie płachty,
/// łącznie z obsługą skróconego imienia typu "I.") i, jeśli jednoznaczne,
/// podstawia pełną, kanoniczną formę zamiast tego, co dokładnie napisano na
/// zdjęciu. Bez tego ta sama osoba wpisana raz jako "Kowalski Jan", a innym
/// razem (albo na innej stronie grafiku) jako "Kowalski J." nie scaliłaby
/// się w jeden wiersz przy zapisie (patrz _save — dopasowanie po nazwisku).
String _resolveName(String ocrName, List<Contact> contacts, String sectionLabel, List<String> warnings) {
  if (ocrName.isEmpty) return ocrName;
  final match = fuzzyNameMatch(ocrName, contacts);
  if (match == null) return ocrName;
  final resolved = '${match.contact.lastName} ${match.contact.firstName}';
  if (nameTokens(ocrName) != nameTokens(resolved)) {
    warnings.add('$sectionLabel: "$ocrName" → "$resolved" (wg spisu telefonów)');
  }
  return resolved;
}

class _OcrPerson {
  final String name;
  final Map<int, GrafikCell> cellsByDay;
  const _OcrPerson(this.name, this.cellsByDay);
}

/// Jedna sekcja odczytana ze zdjęcia, już rozwiązana do właściwego id/etykiety
/// w naszym systemie (patrz [teamIdForArabicNumber]) — grafik zapisuje numer
/// drużyny cyfrą arabską ("Drużyna 19"), a reszta aplikacji rzymską ("XIX").
class _OcrSection {
  final String rawLabel;
  final String resolvedId;
  final String resolvedLabel;
  final bool isReserve;
  final List<_OcrPerson> people;
  bool selected = true;

  _OcrSection({
    required this.rawLabel,
    required this.resolvedId,
    required this.resolvedLabel,
    required this.isReserve,
    required this.people,
  });
}

/// Odczyt grafiku miesięcznego ze zdjęcia modelem wizyjnym (Cloud Function
/// `parseRosterPhoto`, docType "grafik") — instruktor robi/wybiera zdjęcia
/// jednej lub kilku stron, dostaje odczytane sekcje do zaznaczenia, a
/// doprecyzowanie pojedynczych komórek robi już zwykłym edytorem na
/// MonthlyScheduleScreen. Import scala się z istniejącymi danymi: osoby
/// dopasowane po nazwisku aktualizują swoje komórki, nowe nazwiska dopisują
/// nowy wiersz; legenda godzin dostaje tylko NOWE kody (nie nadpisuje już
/// ręcznie poprawionych wpisów).
class GrafikPhotoImportScreen extends StatefulWidget {
  final String line;
  final int year;
  final int month;

  const GrafikPhotoImportScreen({super.key, required this.line, required this.year, required this.month});

  @override
  State<GrafikPhotoImportScreen> createState() => _GrafikPhotoImportScreenState();
}

class _GrafikPhotoImportScreenState extends State<GrafikPhotoImportScreen> {
  final _sync = MonthlyScheduleSyncService();

  final List<PlatformFile> _files = [];
  bool _isSending = false;
  bool _isSaving = false;
  String? _errorMessage;
  List<String> _warnings = const [];
  List<_OcrSection>? _sections;
  Map<String, String> _legend = const {};

  Future<void> _pickFiles() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png'],
      allowMultiple: true,
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;

    setState(() {
      for (final file in result.files) {
        if (_files.length >= 3) break;
        final bytes = file.bytes;
        final extension = file.extension?.toLowerCase();
        if (bytes == null || extension == null || !_contentTypesByExtension.containsKey(extension)) {
          continue;
        }
        _files.add(file);
      }
    });
  }

  void _removeFile(int index) => setState(() => _files.removeAt(index));

  ({String id, String label, bool isReserve}) _resolveSection(String rawLabel) {
    final match = _teamNumberInLabel.firstMatch(rawLabel);
    if (match != null) {
      final n = int.tryParse(match.group(1)!);
      if (n != null) {
        final id = teamIdForArabicNumber(widget.line, n);
        if (id != null) return (id: id, label: 'Drużyna $id', isReserve: false);
      }
    }
    // Sekcja drużyny instruktorów bywa podpisana samą nazwą linii (np.
    // "Linia 1 - M1"), bez słowa "Drużyna" — rozpoznajemy ją osobno,
    // zamiast wpadała do rezerwy razem z prawdziwymi rezerwowymi.
    if (_hasInstructorToken(rawLabel)) {
      return (id: widget.line, label: 'Drużyna ${widget.line}', isReserve: false);
    }
    // Rezerwa dzieli się na kilka niezależnych grup wg przypisania (np.
    // "Rezerwa A01", "Rezerwa A11/A23", "1/PM5") — każda taka etykieta to
    // WŁASNA sekcja, nie jedna wspólna pula (patrz reserveSectionId).
    final cleaned = rawLabel.trim().isEmpty ? 'Rezerwa' : rawLabel.trim();
    return (id: reserveSectionId(cleaned), label: cleaned, isReserve: true);
  }

  Future<void> _submit() async {
    if (_files.isEmpty) return;
    setState(() {
      _isSending = true;
      _errorMessage = null;
    });

    try {
      final images = _files.map((f) {
        final extension = f.extension!.toLowerCase();
        return {
          'data': base64Encode(f.bytes!),
          'contentType': _contentTypesByExtension[extension]!,
        };
      }).toList();

      final functions = FirebaseFunctions.instanceFor(region: 'europe-west1');
      final callable = functions.httpsCallable(
        'parseRosterPhoto',
        options: HttpsCallableOptions(timeout: const Duration(seconds: 170)),
      );
      final callableFuture = callable.call({'images': images, 'docType': 'grafik'});
      final directoryFuture = DirectoryRepository().getContacts();
      final response = await callableFuture;
      final allContacts = (await directoryFuture).contacts;
      _applyParsed(_asStringMap(response.data), allContacts);
    } on FirebaseFunctionsException catch (e) {
      setState(() => _errorMessage = _messageForError(e));
    } catch (_) {
      setState(() => _errorMessage = 'Nie udało się odczytać zdjęcia — spróbuj ponownie');
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  /// Wczytuje gotowy odczyt z pliku JSON, z pominięciem modelu wizyjnego.
  ///
  /// Dwa zastosowania: grafik przepisany ręcznie (gdy odczyt ze zdjęcia
  /// wychodzi zbyt niepewnie) oraz, docelowo, konwersja z Excela — w obu
  /// wypadkach plik ma ten sam kształt co odpowiedź `parseRosterPhoto`, więc
  /// dalej idzie tą samą ścieżką: dopasowanie nazwisk do spisu telefonów,
  /// podgląd do zaznaczenia i to samo scalanie przy zapisie.
  ///
  /// Oczekiwany kształt:
  /// {
  ///   "sections": [
  ///     {"label": "Drużyna 19", "people": [
  ///       {"name": "Kowalski Jan", "cells": [
  ///         {"day": 1, "text": "2/A1"},
  ///         {"day": 2, "dayOff": "wolne"}
  ///       ]}
  ///     ]}
  ///   ],
  ///   "legend": [{"code": "2", "hours": "13:40-21:40"}],
  ///   "warnings": ["..."]
  /// }
  Future<void> _importFromJson() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
      withData: true,
    );
    final bytes = result?.files.single.bytes;
    if (bytes == null) return;

    setState(() {
      _isSending = true;
      _errorMessage = null;
    });
    try {
      final data = _asStringMap(jsonDecode(utf8.decode(bytes)));
      final allContacts = (await DirectoryRepository().getContacts()).contacts;
      _applyParsed(data, allContacts);
      if (_sections?.isEmpty ?? true) {
        setState(() => _errorMessage = 'Plik nie zawiera żadnej sekcji z osobami — sprawdź jego format.');
      }
    } catch (_) {
      setState(() => _errorMessage = 'Nie udało się odczytać pliku — czy to poprawny JSON we wskazanym formacie?');
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  /// Wspólne dla obu źródeł (zdjęcie i plik) — ten sam kształt danych, więc
  /// i ta sama walidacja nazwisk oraz ostrzeżenia.
  void _applyParsed(Map<String, dynamic> data, List<Contact> allContacts) {
    {
      final modelWarnings = ((data['warnings'] as List?) ?? []).map((w) => w.toString()).toList();
      final nameWarnings = <String>[];

      final rawSections = (data['sections'] as List?) ?? [];
      final sections = rawSections.map((raw) {
        final map = _asStringMap(raw);
        final label = map['label'] as String? ?? '';
        final resolved = _resolveSection(label);
        final rawPeople = (map['people'] as List?) ?? [];
        final people = rawPeople.map((rp) {
          final pMap = _asStringMap(rp);
          final rawName = _stripTrailingNumber((pMap['name'] as String? ?? '').trim());
          final name = _resolveName(rawName, allContacts, resolved.label, nameWarnings);
          final rawCells = (pMap['cells'] as List?) ?? [];
          final cells = <int, GrafikCell>{};
          for (final rc in rawCells) {
            final cMap = _asStringMap(rc);
            final day = (cMap['day'] as num?)?.toInt();
            if (day == null || day < 1 || day > 31) continue;
            final cell = GrafikCell(
              dayOffType: GrafikDayOffTypeCode.fromCode(cMap['dayOff'] as String?),
              text: (cMap['text'] as String? ?? '').trim(),
            );
            if (!cell.isEmpty) cells[day] = cell;
          }
          return _OcrPerson(name, cells);
        }).where((p) => p.name.isNotEmpty).toList();

        return _OcrSection(
          rawLabel: label,
          resolvedId: resolved.id,
          resolvedLabel: resolved.label,
          isReserve: resolved.isReserve,
          people: people,
        );
      }).where((s) => s.people.isNotEmpty).toList();

      final rawLegend = (data['legend'] as List?) ?? [];
      final legend = <String, String>{};
      for (final rl in rawLegend) {
        final lMap = _asStringMap(rl);
        final code = (lMap['code'] as String? ?? '').trim();
        final hours = (lMap['hours'] as String? ?? '').trim();
        if (code.isNotEmpty && hours.isNotEmpty) legend[code] = hours;
      }

      setState(() {
        _sections = sections;
        _legend = legend;
        _warnings = [...modelWarnings, ...nameWarnings];
      });
    }
  }

  String _messageForError(FirebaseFunctionsException e) {
    switch (e.code) {
      case 'unauthenticated':
        return 'Zaloguj się ponownie i spróbuj jeszcze raz';
      case 'permission-denied':
        return 'Tylko instruktor lub administrator może importować grafik ze zdjęcia';
      case 'not-found':
        return 'Funkcja odczytu zdjęć nie jest jeszcze wdrożona';
      case 'deadline-exceeded':
        return 'Odczyt trwał zbyt długo — spróbuj z mniejszą liczbą zdjęć';
      default:
        return e.message ?? 'Nie udało się odczytać zdjęcia';
    }
  }

  String _normalizeName(String s) => s.toLowerCase().trim().replaceAll(RegExp(r'\s+'), ' ');

  Future<void> _save() async {
    setState(() => _isSaving = true);
    try {
      final current = await _sync.get(line: widget.line, year: widget.year, month: widget.month);
      final sections = List<GrafikSection>.from(current?.sections ?? const []);
      final legend = Map<String, String>.from(current?.hourLegend ?? const {});

      for (final entry in _sections!) {
        if (!entry.selected) continue;
        final idx = sections.indexWhere((s) => s.id == entry.resolvedId);
        final base = idx != -1
            ? sections[idx]
            : GrafikSection(id: entry.resolvedId, label: entry.resolvedLabel, isReserve: entry.isReserve);
        final people = List<GrafikPerson>.from(base.people);
        for (final p in entry.people) {
          final matchIdx = people.indexWhere((existing) => _normalizeName(existing.name) == _normalizeName(p.name));
          if (matchIdx != -1) {
            final mergedCells = Map<int, GrafikCell>.from(people[matchIdx].cellsByDay)..addAll(p.cellsByDay);
            people[matchIdx] = GrafikPerson(id: people[matchIdx].id, name: people[matchIdx].name, cellsByDay: mergedCells);
          } else {
            final id = '${DateTime.now().millisecondsSinceEpoch}_${people.length}_${entry.resolvedId}';
            people.add(GrafikPerson(id: id, name: p.name, cellsByDay: p.cellsByDay));
          }
        }
        final updated = base.copyWithPeople(people);
        if (idx != -1) {
          sections[idx] = updated;
        } else {
          sections.add(updated);
        }
      }

      // Legenda dostaje tylko NOWE kody — nie nadpisujemy już ręcznie
      // poprawionych godzin dla kodu, który akurat też wyszedł z OCR.
      for (final e in _legend.entries) {
        legend.putIfAbsent(e.key, () => e.value);
      }

      await _sync.save(MonthlySchedule(
        line: widget.line,
        year: widget.year,
        month: widget.month,
        sections: sections,
        hourLegend: legend,
      ));
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) setState(() => _errorMessage = 'Nie udało się zapisać — spróbuj ponownie');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasResults = _sections != null;
    return Scaffold(
      appBar: AppBar(title: const Text('Import grafiku')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!hasResults) ...[
            Text('${widget.line} · ${widget.month}.${widget.year}', style: const TextStyle(color: Colors.grey)),
            const SizedBox(height: 8),
            const Text(
              'Wybierz zdjęcia stron grafiku (do 3 naraz — grafik ma dużo więcej danych na komórkę niż '
              'płachta, więc odczyt trwa dłużej; dla całego miesiąca potrzeba kilku podejść, strona po '
              'stronie — zacznij od 1 zdjęcia). Odczyt robi model wizyjny — sprawdź wynik przed zapisem, '
              'ewentualne pojedyncze błędy popraw później zwykłym edytorem w tabeli.',
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _files.length >= 3 ? null : _pickFiles,
              icon: const Icon(Icons.add_photo_alternate),
              label: Text(_files.isEmpty ? 'Wybierz zdjęcia' : 'Dodaj kolejne'),
            ),
            if (_files.isNotEmpty) ...[
              const SizedBox(height: 12),
              ...List.generate(_files.length, (index) {
                final file = _files[index];
                return ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: Image.memory(file.bytes!, width: 40, height: 40, fit: BoxFit.cover),
                  ),
                  title: Text('${index + 1}. ${file.name}', overflow: TextOverflow.ellipsis),
                  trailing: IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: 'Usuń',
                    onPressed: () => _removeFile(index),
                  ),
                );
              }),
            ],
            if (_errorMessage != null) ...[
              const SizedBox(height: 16),
              Text(_errorMessage!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: (_files.isEmpty || _isSending) ? null : _submit,
              icon: _isSending
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.document_scanner),
              label: Text(_isSending ? 'Odczytuję...' : 'Odczytaj zdjęcia'),
            ),
            const Divider(height: 32),
            Text(
              'Albo wczytaj gotowy odczyt z pliku JSON — z pominięciem modelu wizyjnego. '
              'Przydaje się, gdy grafik został przepisany ręcznie albo przygotowany z Excela; '
              'dalej idzie tak samo (sprawdzenie nazwisk ze spisem, podgląd, scalenie).',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.grey),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _isSending ? null : _importFromJson,
              icon: const Icon(Icons.upload_file),
              label: const Text('Wczytaj z pliku JSON'),
            ),
          ] else ...[
            if (_warnings.isNotEmpty)
              Card(
                color: Colors.amber.withValues(alpha: 0.15),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Warto sprawdzić:', style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      ...(_warnings.map((w) => Text('• $w', style: const TextStyle(fontSize: 12)))),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 8),
            Text(
              _sections!.isEmpty
                  ? 'Nie znaleziono żadnych sekcji na zdjęciu.'
                  : 'Odznacz sekcje, których nie chcesz zapisywać. Osoby dopasowane po nazwisku do już '
                      'istniejących w tabeli zaktualizują swoje komórki, nowe nazwiska dopiszą nowy wiersz.'
                      '${_legend.isNotEmpty ? ' Znaleziono też ${_legend.length} wpis(ów) legendy godzin (${_legend.entries.map((e) => '${e.key} ${e.value}').join(', ')}) — dopiszą się tylko nowe kody.' : ''}',
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 8),
            ..._sections!.map(_buildSectionTile),
            if (_errorMessage != null) ...[
              const SizedBox(height: 16),
              Text(_errorMessage!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: (_isSaving || _sections!.isEmpty) ? null : _save,
              icon: const Icon(Icons.save),
              label: Text(_isSaving ? 'Zapisywanie...' : 'Zapisz do grafiku'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSectionTile(_OcrSection entry) {
    String summarize(_OcrPerson p) {
      final filled = p.cellsByDay.values.where((c) => c.dayOffType == GrafikDayOffType.none).length;
      final off = p.cellsByDay.length - filled;
      return '${p.name} — $filled dni z wpisem${off > 0 ? ', $off wolnych' : ''}';
    }

    return CheckboxListTile(
      value: entry.selected,
      onChanged: (v) => setState(() => entry.selected = v ?? true),
      title: Text(entry.resolvedLabel, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(
        '${entry.rawLabel != entry.resolvedLabel ? '(odczytano: "${entry.rawLabel}")\n' : ''}'
        '${entry.people.map(summarize).join('\n')}',
        style: const TextStyle(fontSize: 12),
      ),
      isThreeLine: entry.people.length > 1,
      controlAffinity: ListTileControlAffinity.leading,
    );
  }
}
