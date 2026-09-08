import 'dart:convert';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../data/repositories/directory_repository.dart';
import '../models/contact.dart';
import '../models/crew_roster.dart';
import '../models/relief_roster.dart';
import '../services/crew_roster_sync_service.dart';
import '../services/relief_roster_sync_service.dart';

const _contentTypesByExtension = {
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
};

/// Rekonwersja mapy zwróconej przez Cloud Function (klucze/wartości bywają
/// typu Object? po stronie web) na Map ze String-owymi kluczami, żeby dało
/// się bezpiecznie użyć istniejących CrewTeam.fromMap/ReliefStation.fromMap.
Map<String, dynamic> _asStringMap(dynamic v) {
  if (v is Map) return v.map((key, value) => MapEntry(key.toString(), _asValue(value)));
  return const {};
}

dynamic _asValue(dynamic v) {
  if (v is Map) return _asStringMap(v);
  if (v is List) return v.map(_asValue).toList();
  return v;
}

const _diacriticsMap = {
  'ą': 'a', 'ć': 'c', 'ę': 'e', 'ł': 'l', 'ń': 'n', 'ó': 'o', 'ś': 's', 'ź': 'z', 'ż': 'z',
};

/// Do porównań: małe litery, bez polskich znaków diakrytycznych — żeby
/// "Lukasz" i "Łukasz" liczyły się jako to samo (OCR bywa niekonsekwentny
/// akurat co do ogonków), zamiast fałszywie zgłaszać to jako niezgodność.
String _normalizeName(String s) {
  final lower = s.toLowerCase().trim();
  final buffer = StringBuffer();
  for (final rune in lower.runes) {
    final ch = String.fromCharCode(rune);
    buffer.write(_diacriticsMap[ch] ?? ch);
  }
  return buffer.toString();
}

Set<String> _nameTokens(String s) =>
    _normalizeName(s).split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toSet();

/// Ujednolica etykietę stacji do formatu litera+cyfry bez separatora (np.
/// "A 7" albo "A-7" -> "A7") — różne osoby piszą tę samą płachtę różnie
/// (potwierdzone przez użytkownika), a modelowi wizyjnemu też się to zdarza
/// mimo instrukcji w promptcie. Bez tego dokładne porównanie tekstu przy
/// zapisie (_save) tworzyłoby duplikat zamiast scalić się z już istniejącą
/// stacją na płachcie. "Rezerwa" i inne opisowe etykiety (bez wzorca
/// litera+cyfry) zostają bez zmian.
final _stationNamePattern = RegExp(r'^([A-Za-z]+)[\s-]+(\d+)$');
String _normalizeStationName(String name) {
  final trimmed = name.trim();
  final match = _stationNamePattern.firstMatch(trimmed);
  if (match == null) return trimmed;
  return '${match.group(1)!.toUpperCase()}${match.group(2)}';
}

/// Odległość edycyjna (Levenshteina) — do wyłapania nazwisk różniących się
/// jedną-dwiema literami, typowego błędu OCR (np. "Domoradzki" zamiast
/// "Gomoradzki").
int _levenshtein(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var prev = List<int>.generate(b.length + 1, (i) => i);
  var curr = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    curr[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      curr[j] = [curr[j - 1] + 1, prev[j] + 1, prev[j - 1] + cost].reduce((x, y) => x < y ? x : y);
    }
    final tmp = prev;
    prev = curr;
    curr = tmp;
  }
  return prev[b.length];
}

/// Szuka osoby o (zwykle) takim samym imieniu i podobnym (dopuszczalnie też
/// identycznym) nazwisku — dopasowanie "po nazwisku", niezależnie od tego,
/// co odczytano jako numer ewidencyjny. Zwraca dopasowanie tylko, jeśli jest
/// jednoznaczne (dokładnie jedna najlepsza kandydatura) — przy niejasności
/// lepiej nic nie zgadywać.
///
/// Płachta czasem skraca imię do samej pierwszej litery (np. przy długim
/// podwójnym nazwisku, żeby się zmieściło) — "Modzelewska-Skoczek I." —
/// wcześniej wymagane było DOKŁADNE dopasowanie całego imienia, więc taki
/// skrót nigdy nie trafiał w nikogo. Jednoliterowe "imię" dopasowuje teraz
/// po PIERWSZEJ LITERZE prawdziwego imienia zamiast wymagać pełnej zgodności
/// — a jeśli to nie rozstrzyga jednoznacznie (dwie osoby o tym samym
/// nazwisku i tej samej pierwszej literze imienia), wciąż zostaje `null`.
({Contact contact, int distance})? _fuzzyNameMatch(String ocrName, List<Contact> contacts) {
  final tokens = _normalizeName(ocrName).split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
  if (tokens.length < 2) return null;
  final ocrFirstNameRaw = tokens.last.replaceAll('.', '');
  final isInitialOnly = ocrFirstNameRaw.length == 1;
  final ocrLastName = tokens.sublist(0, tokens.length - 1).join(' ');

  Contact? best;
  var bestDistance = 1 << 30;
  var ambiguous = false;
  for (final c in contacts) {
    final contactFirstName = _normalizeName(c.firstName);
    final firstNameMatches = isInitialOnly
        ? contactFirstName.startsWith(ocrFirstNameRaw)
        : contactFirstName == ocrFirstNameRaw;
    if (!firstNameMatches) continue;
    final distance = _levenshtein(ocrLastName, _normalizeName(c.lastName));
    final maxAllowed = ocrLastName.length <= 4 ? 1 : 2;
    if (distance > maxAllowed) continue;
    if (distance < bestDistance) {
      bestDistance = distance;
      best = c;
      ambiguous = false;
    } else if (distance == bestDistance) {
      ambiguous = true;
    }
  }
  if (ambiguous || best == null) return null;
  return (contact: best, distance: bestDistance);
}

class _CrossCheckResult {
  final String name;
  final String evidenceNumber;
  final String driverNumber;
  const _CrossCheckResult(this.name, this.evidenceNumber, this.driverNumber);
}

/// Podstawia dane z konkretnego kontaktu, dopisując do [warnings] właściwy
/// komunikat w zależności od tego, które pole (nazwisko, numer, albo oba)
/// różniło się od odczytanego tekstu — żeby instruktor od razu wiedział, co
/// dokładnie zostało poprawione i na jakiej podstawie.
_CrossCheckResult _acceptMatch({
  required Contact contact,
  required String ocrName,
  required String ocrNumber,
  required String driverNumber,
  required bool isTraineeSlot,
  required String label,
  required List<String> warnings,
}) {
  final realName = '${contact.lastName} ${contact.firstName}';
  final nameOk = _nameTokens(ocrName) == _nameTokens('${contact.firstName} ${contact.lastName}');
  final numberOk = ocrNumber == contact.evidenceNumber;
  final numberLabel = ocrNumber.isEmpty ? 'brak' : ocrNumber;

  if (!nameOk && numberOk) {
    warnings.add('$label: poprawiono nazwisko dla nr $ocrNumber ("$ocrName" → "$realName" wg spisu telefonów)');
  } else if (nameOk && !numberOk) {
    warnings.add(
      '$label: nazwisko "$realName" się zgadza, ale numer ewidencyjny ($numberLabel) nie — '
      'poprawiono na nr ${contact.evidenceNumber} wg spisu telefonów',
    );
  } else if (!nameOk && !numberOk) {
    warnings.add(
      '$label: "$ocrName" (nr $numberLabel) nie pasuje dokładnie do spisu — dopasowano po podobnym '
      'nazwisku do "$realName" (nr ${contact.evidenceNumber}). To sugestia, sprawdź na zdjęciu!',
    );
  }
  final realDriverNumber = isTraineeSlot ? '000' : (contact.driverNumber ?? driverNumber);
  return _CrossCheckResult(realName, contact.evidenceNumber, realDriverNumber);
}

/// Sprawdza odczytany wpis (maszynista/kursant/wpis stacji) względem spisu
/// telefonów, biorąc pod uwagę ZARÓWNO numer, jak i nazwisko — a nie tylko
/// numer. OCR czasem myli pojedynczą cyfrę w numerze przy poprawnie
/// odczytanym nazwisku (i odwrotnie), więc obie ścieżki muszą móc "wygrać":
/// jeśli numer pasuje do kogoś, ale nazwisko pasuje dokładniej/lepiej do
/// kogoś innego (albo tej samej osoby, tylko numer akurat nie), ufamy
/// silniejszemu sygnałowi. Gdy nic się nie zgadza, zostawia pole puste
/// zamiast zapisywać niepotwierdzone dane — instruktor uzupełni ręcznie,
/// patrząc na zdjęcie (patrz żądanie użytkownika).
_CrossCheckResult _crossCheck({
  required String name,
  required String evidenceNumber,
  required String driverNumber,
  required Map<String, Contact> byNumber,
  required List<Contact> allContacts,
  required String label,
  required bool isTraineeSlot,
  required List<String> warnings,
}) {
  if (evidenceNumber.isEmpty && name.isEmpty) {
    return _CrossCheckResult(name, evidenceNumber, driverNumber);
  }

  final numberMatch = evidenceNumber.isNotEmpty ? byNumber[evidenceNumber] : null;
  final fuzzy = name.isNotEmpty ? _fuzzyNameMatch(name, allContacts) : null;

  // Numer i nazwisko wskazują tę samą osobę — nic nie trzeba zgadywać.
  if (numberMatch != null && fuzzy != null && fuzzy.contact.evidenceNumber == numberMatch.evidenceNumber) {
    return _acceptMatch(
      contact: numberMatch,
      ocrName: name,
      ocrNumber: evidenceNumber,
      driverNumber: driverNumber,
      isTraineeSlot: isTraineeSlot,
      label: label,
      warnings: warnings,
    );
  }

  // Nazwisko da się dopasować (dokładnie albo prawie) — ufamy mu bardziej
  // niż numerowi, nawet gdy numer wskazuje kogoś innego: pojedyncza
  // pomylona cyfra to częstszy błąd OCR niż trafienie w cudzy realny numer.
  if (fuzzy != null) {
    return _acceptMatch(
      contact: fuzzy.contact,
      ocrName: name,
      ocrNumber: evidenceNumber,
      driverNumber: driverNumber,
      isTraineeSlot: isTraineeSlot,
      label: label,
      warnings: warnings,
    );
  }

  // Nazwiska nie dało się dopasować do nikogo — ostatnia deska ratunku:
  // numer wskazuje realną osobę, więc ufamy jemu.
  if (numberMatch != null) {
    return _acceptMatch(
      contact: numberMatch,
      ocrName: name,
      ocrNumber: evidenceNumber,
      driverNumber: driverNumber,
      isTraineeSlot: isTraineeSlot,
      label: label,
      warnings: warnings,
    );
  }

  if (name.isNotEmpty) {
    final numberLabel = evidenceNumber.isEmpty ? 'brak' : evidenceNumber;
    warnings.add('$label: "$name" (nr $numberLabel) nie znaleziony w spisie telefonów — pominięto, uzupełnij ręcznie');
  }
  return const _CrossCheckResult('', '', '');
}

ShiftAssignment _correctedAssignment(
  ShiftAssignment s,
  String context,
  Map<String, Contact> byNumber,
  List<Contact> allContacts,
  List<String> warnings,
) {
  final machinist = _crossCheck(
    name: s.machinistName,
    evidenceNumber: s.machinistEvidenceNumber,
    driverNumber: s.machinistDriverNumber,
    byNumber: byNumber,
    allContacts: allContacts,
    label: '$context, maszynista',
    isTraineeSlot: false,
    warnings: warnings,
  );
  final trainee = _crossCheck(
    name: s.traineeName,
    evidenceNumber: s.traineeEvidenceNumber,
    driverNumber: s.traineeDriverNumber,
    byNumber: byNumber,
    allContacts: allContacts,
    label: '$context, kursant',
    isTraineeSlot: true,
    warnings: warnings,
  );
  return ShiftAssignment(
    machinistName: machinist.name,
    machinistEvidenceNumber: machinist.evidenceNumber,
    machinistDriverNumber: machinist.driverNumber,
    traineeName: trainee.name,
    traineeEvidenceNumber: trainee.evidenceNumber,
    traineeDriverNumber: trainee.driverNumber,
  );
}

class _TeamEntry {
  final CrewTeam team;
  bool selected = true;
  _TeamEntry(this.team);
}

class _StationEntry {
  final ReliefStation station;
  bool selected = true;
  _StationEntry(this.station);
}

/// Odczyt płachty ze zdjęcia modelem wizyjnym (Cloud Function
/// `parseRosterPhoto`) — instruktor robi/wybiera zdjęcie, dostaje odczytane
/// drużyny/stacje do zaznaczenia (bez zaznaczenia = pominięte przy zapisie),
/// a doprecyzowanie pojedynczych pól robi już zwykłym edytorem na
/// DutyRosterScreen, tak jak przy ręcznym wpisywaniu. Import nie nadpisuje
/// pola "obieg i pociąg" istniejących drużyn — tego płachta na zdjęciu i tak
/// nie zawiera, instruktor wpisuje to osobno w ciągu dnia.
class RosterPhotoImportScreen extends StatefulWidget {
  final String line;
  final String date;
  final String docType; // 'crew' albo 'relief'

  const RosterPhotoImportScreen({
    super.key,
    required this.line,
    required this.date,
    required this.docType,
  });

  @override
  State<RosterPhotoImportScreen> createState() => _RosterPhotoImportScreenState();
}

class _RosterPhotoImportScreenState extends State<RosterPhotoImportScreen> {
  final _crewSync = CrewRosterSyncService();
  final _reliefSync = ReliefRosterSyncService();

  final List<PlatformFile> _files = [];
  bool _isSending = false;
  bool _isSaving = false;
  String? _errorMessage;
  List<String> _warnings = const [];
  List<_TeamEntry>? _teams;
  List<_StationEntry>? _stations;

  // 'combined': weekendowa płachta M1 i wszystkie płachty M2 mieszczą
  // drużyny i rezerwę manewrową na jednej kartce (patrz duty_roster_screen
  // ._openPhotoImport) — wtedy chcemy OBIE struktury z jednego odczytu,
  // zamiast robić dwa osobne przebiegi na tym samym zdjęciu.
  bool get _wantsCrew => widget.docType == 'crew' || widget.docType == 'combined';
  bool get _wantsRelief => widget.docType == 'relief' || widget.docType == 'combined';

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
        if (_files.length >= 4) break;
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
        options: HttpsCallableOptions(timeout: const Duration(seconds: 110)),
      );
      final callableFuture = callable.call({'images': images, 'docType': widget.docType});
      final directoryFuture = DirectoryRepository().getContacts();
      final response = await callableFuture;
      final data = _asStringMap(response.data);
      final modelWarnings = ((data['warnings'] as List?) ?? []).map((w) => w.toString()).toList();

      final allContacts = (await directoryFuture).contacts;
      final byNumber = <String, Contact>{
        for (final c in allContacts)
          if (c.evidenceNumber.isNotEmpty) c.evidenceNumber: c,
      };
      final crossCheckWarnings = <String>[];

      if (_wantsCrew) {
        final rawTeams = ((data['teams'] as List?) ?? [])
            .map((t) => CrewTeam.fromMap(_asStringMap(t)))
            .where((t) => t.id.isNotEmpty);
        final teams = rawTeams.map((rawTeam) {
          // OCR czasem odczytuje drużynę instruktorów jako "MI"/"M I" (tak
          // jak bywa wypisane na papierze), a nie "M1" — normalizujemy do
          // nazwy linii, żeby scaliło się z już istniejącą drużyną zamiast
          // dodawać duplikat.
          final id = isInstructorTeamId(rawTeam.id) ? widget.line : rawTeam.id;
          final team = CrewTeam(
            id: id,
            obiegAndTrain: rawTeam.obiegAndTrain,
            shift1: rawTeam.shift1,
            shift2: rawTeam.shift2,
            shift3: rawTeam.shift3,
          );
          final corrected = team.copyWith(
            shift1: _correctedAssignment(
                team.shift1, 'Drużyna ${team.id}, I zmiana', byNumber, allContacts, crossCheckWarnings),
            shift2: _correctedAssignment(
                team.shift2, 'Drużyna ${team.id}, II zmiana', byNumber, allContacts, crossCheckWarnings),
            shift3: _correctedAssignment(
                team.shift3, 'Drużyna ${team.id}, III zmiana', byNumber, allContacts, crossCheckWarnings),
          );
          return _TeamEntry(corrected);
        }).toList()
          ..sort((a, b) => compareTeamIds(a.team.id, b.team.id));
        setState(() => _teams = teams);
      }
      if (_wantsRelief) {
        final rawStations = ((data['stations'] as List?) ?? [])
            .map((s) => ReliefStation.fromMap(_asStringMap(s)))
            .where((s) => s.name.isNotEmpty);
        // Grupowanie po znormalizowanej nazwie (patrz _normalizeStationName)
        // — dwie różne pisownie tej samej stacji w jednym odczycie scalają
        // się w jedną kartę do zaznaczenia, zamiast dwóch osobnych.
        final entriesByStation = <String, List<ReliefEntry>>{};
        final stationOrder = <String>[];
        for (final station in rawStations) {
          final normalizedName = _normalizeStationName(station.name);
          final entries = station.entries
              .map((e) {
                final r = _crossCheck(
                  name: e.name,
                  evidenceNumber: e.evidenceNumber,
                  driverNumber: '',
                  byNumber: byNumber,
                  allContacts: allContacts,
                  label: 'Stacja $normalizedName',
                  isTraineeSlot: false,
                  warnings: crossCheckWarnings,
                );
                return ReliefEntry(name: r.name, evidenceNumber: r.evidenceNumber, note: e.note, shift: e.shift);
              })
              .where((e) => e.name.isNotEmpty)
              .toList();
          if (!entriesByStation.containsKey(normalizedName)) stationOrder.add(normalizedName);
          (entriesByStation[normalizedName] ??= []).addAll(entries);
        }
        final stations = stationOrder
            .map((name) => _StationEntry(ReliefStation(name: name, entries: entriesByStation[name]!)))
            .toList();
        setState(() => _stations = stations);
      }
      setState(() => _warnings = [...modelWarnings, ...crossCheckWarnings]);
    } on FirebaseFunctionsException catch (e) {
      setState(() => _errorMessage = _messageForError(e));
    } catch (_) {
      setState(() => _errorMessage = 'Nie udało się odczytać zdjęcia — spróbuj ponownie');
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  String _messageForError(FirebaseFunctionsException e) {
    switch (e.code) {
      case 'unauthenticated':
        return 'Zaloguj się ponownie i spróbuj jeszcze raz';
      case 'permission-denied':
        return 'Tylko instruktor lub administrator może importować płachtę ze zdjęcia';
      case 'not-found':
        return 'Funkcja odczytu zdjęć nie jest jeszcze wdrożona';
      case 'deadline-exceeded':
        return 'Odczyt trwał zbyt długo — spróbuj z mniejszą liczbą zdjęć';
      default:
        return e.message ?? 'Nie udało się odczytać zdjęcia';
    }
  }

  Future<void> _save() async {
    setState(() => _isSaving = true);
    try {
      if (_teams != null) {
        final current = await _crewSync.get(line: widget.line, date: widget.date);
        final teams = List<CrewTeam>.from(current?.teams ?? []);
        for (final entry in _teams!) {
          if (!entry.selected) continue;
          final index = teams.indexWhere((t) => t.id == entry.team.id);
          if (index != -1) {
            teams[index] = teams[index].copyWith(
              shift1: entry.team.shift1,
              shift2: entry.team.shift2,
              shift3: entry.team.shift3,
            );
          } else {
            teams.add(entry.team);
          }
        }
        await _crewSync.save(CrewRoster(line: widget.line, date: widget.date, teams: teams));
      }
      if (_stations != null) {
        final current = await _reliefSync.get(line: widget.line, date: widget.date);
        final stations = List<ReliefStation>.from(current?.stations ?? []);
        for (final entry in _stations!) {
          if (!entry.selected) continue;
          final index = stations.indexWhere((s) => s.name == entry.station.name);
          if (index != -1) {
            stations[index] = entry.station;
          } else {
            stations.add(entry.station);
          }
        }
        await _reliefSync.save(ReliefRoster(line: widget.line, date: widget.date, stations: stations));
      }
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) setState(() => _errorMessage = 'Nie udało się zapisać — spróbuj ponownie');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasResults = _teams != null || _stations != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(switch (widget.docType) {
          'crew' => 'Import płachty drużyn ze zdjęcia',
          'relief' => 'Import płachty rezerwy ze zdjęcia',
          _ => 'Import płachty ze zdjęcia (drużyny + rezerwa)',
        }),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!hasResults) ...[
            Text('${widget.line} · ${widget.date}', style: const TextStyle(color: Colors.grey)),
            const SizedBox(height: 8),
            const Text(
              'Wybierz zdjęcie(a) płachty (do 4). Odczyt robi model wizyjny — sprawdź wynik przed '
              'zapisem, ewentualne pojedyncze błędy popraw później zwykłym edytorem na płachcie.',
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _files.length >= 4 ? null : _pickFiles,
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
            const Text(
              'Numery ewidencyjne są już sprawdzone ze spisem telefonów: nazwiska poprawione przy '
              'zgodnym numerze, a wpisy z nierozpoznanym numerem pominięte (patrz uwagi wyżej). '
              'Odznacz wpisy, których nie chcesz zapisywać. Reszta zastąpi dane tych samych '
              'drużyn/stacji w istniejącej płachcie (numer obiegu i pociągu zostaje bez zmian).',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 8),
            // Nagłówki sekcji tylko gdy oba typy są naraz (docType 'combined')
            // — przy pojedynczym typie byłyby zbędne, jedyny nagłówek to już
            // tytuł ekranu.
            if (_teams != null) ...[
              if (_stations != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text('Drużyny', style: Theme.of(context).textTheme.titleSmall),
                ),
              ..._teams!.map(_buildTeamTile),
            ],
            if (_stations != null) ...[
              if (_teams != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text('Maszyniści manewrowi', style: Theme.of(context).textTheme.titleSmall),
                ),
              ..._stations!.map(_buildStationTile),
            ],
            if (_errorMessage != null) ...[
              const SizedBox(height: 16),
              Text(_errorMessage!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _isSaving ? null : _save,
              icon: const Icon(Icons.save),
              label: Text(_isSaving ? 'Zapisywanie...' : 'Zapisz do płachty'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTeamTile(_TeamEntry entry) {
    final team = entry.team;
    String shiftSummary(ShiftAssignment s) {
      if (s.machinistName.isEmpty) return '—';
      final trainee = s.traineeName.isNotEmpty ? ' + kursant ${s.traineeName}' : '';
      return '${s.machinistName} (${s.machinistEvidenceNumber})$trainee';
    }

    return CheckboxListTile(
      value: entry.selected,
      onChanged: (v) => setState(() => entry.selected = v ?? true),
      title: Text('Drużyna ${team.id}', style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(
        'I: ${shiftSummary(team.shift1)}\nII: ${shiftSummary(team.shift2)}\nIII: ${shiftSummary(team.shift3)}',
        style: const TextStyle(fontSize: 12),
      ),
      isThreeLine: true,
      controlAffinity: ListTileControlAffinity.leading,
    );
  }

  Widget _buildStationTile(_StationEntry entry) {
    final station = entry.station;
    String romanShift(int shift) => switch (shift) {
          1 => 'I',
          2 => 'II',
          _ => 'III',
        };
    final summary = station.entries.isEmpty
        ? '—'
        : station.entries
            .map((e) =>
                'Zm.${romanShift(e.shift)}: ${e.name} (${e.evidenceNumber})${e.note.isNotEmpty ? ' — ${e.note}' : ''}')
            .join('\n');

    return CheckboxListTile(
      value: entry.selected,
      onChanged: (v) => setState(() => entry.selected = v ?? true),
      title: Text(station.name, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(summary, style: const TextStyle(fontSize: 12)),
      isThreeLine: station.entries.length > 1,
      controlAffinity: ListTileControlAffinity.leading,
    );
  }
}
