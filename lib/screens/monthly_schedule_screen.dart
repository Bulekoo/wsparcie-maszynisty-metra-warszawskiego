import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repositories/schedule_repository.dart';
import '../models/crew_roster.dart' show defaultTeamIds;
import '../models/metro_line.dart';
import '../models/monthly_schedule.dart';
import '../models/user_role.dart';
import '../providers/auth_provider.dart';
import '../services/monthly_schedule_sync_service.dart';
import 'grafik_photo_import_screen.dart';

const _monthNames = [
  'Styczeń', 'Luty', 'Marzec', 'Kwiecień', 'Maj', 'Czerwiec', //
  'Lipiec', 'Sierpień', 'Wrzesień', 'Październik', 'Listopad', 'Grudzień',
];
const _weekdayShort = ['Pn', 'Wt', 'Śr', 'Cz', 'Pt', 'So', 'Nd'];

/// Jeden wyświetlany wiersz tabeli: albo nagłówek sekcji (drużyny/rezerwy,
/// [person] == null), albo konkretna nazwana osoba w tej sekcji —
/// prawdziwy papierowy grafik ma po kilka osób pod każdą drużyną, nie
/// jeden wiersz na drużynę (patrz komentarz w monthly_schedule.dart).
class _DisplayRow {
  final GrafikSection section;
  final GrafikPerson? person;
  const _DisplayRow(this.section, this.person);
  bool get isHeader => person == null;
}

/// Testowa, tabelaryczna wersja grafiku miesięcznego — obok grafików
/// wgrywanych jako zdjęcia (patrz RosterScreen). Sekcje to drużyny (patrz
/// crew_roster.dart) i pula ręcznie dodawanych maszynistów rezerwowych
/// (nie mają stałej drużyny); w każdej sekcji instruktor dopisuje osoby.
/// Komórka to wolny tekst dokładnie jak na papierze (numer zmiany,
/// "2/A1"/"3/M1" gdy praca jest w innej drużynie/na innej stacji, albo kod
/// nieobecności typu "UW"/"BHP") plus opcjonalny kolor dnia wolnego.
class MonthlyScheduleScreen extends StatefulWidget {
  const MonthlyScheduleScreen({super.key});

  @override
  State<MonthlyScheduleScreen> createState() => _MonthlyScheduleScreenState();
}

class _MonthlyScheduleScreenState extends State<MonthlyScheduleScreen> {
  static const _hourRangesLegend =
      '5-13 · 5:30-13:30 · 6-14 · 8-16 · 13-21 · 13:30-21:30 · 14-22 · 16-24 · 22-6 (zależy od drużyny/kodu, czasem inne)';
  static const _cellSize = 36.0;
  static const _rowHeight = 30.0;
  static const _labelWidth = 110.0;

  final _scheduleRepo = ScheduleRepository();
  final _sync = MonthlyScheduleSyncService();
  final _vScroll = ScrollController();
  final _vScrollLabels = ScrollController();
  final _hScroll = ScrollController();

  List<MetroLine> _lines = [];
  int? _lineId;
  String? _lineName;
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month, 1);

  StreamSubscription<MonthlySchedule?>? _sub;
  MonthlySchedule? _schedule;
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadLines();
    _vScroll.addListener(() {
      if (_vScrollLabels.hasClients && _vScrollLabels.offset != _vScroll.offset) {
        _vScrollLabels.jumpTo(_vScroll.offset);
      }
    });
    _vScrollLabels.addListener(() {
      if (_vScroll.hasClients && _vScroll.offset != _vScrollLabels.offset) {
        _vScroll.jumpTo(_vScrollLabels.offset);
      }
    });
  }

  Future<void> _loadLines() async {
    final lines = await _scheduleRepo.getLines();
    if (!mounted) return;
    setState(() => _lines = lines);
    if (lines.isNotEmpty) _selectLine(lines.first);
  }

  void _selectLine(MetroLine line) {
    setState(() {
      _lineId = line.id;
      _lineName = line.name;
      _schedule = null;
      _isLoading = true;
    });
    _resubscribe();
  }

  void _resubscribe() {
    _sub?.cancel();
    final line = _lineName;
    if (line == null) return;
    _sub = _sync.watch(line: line, year: _month.year, month: _month.month).listen((s) {
      if (!mounted) return;
      setState(() {
        _schedule = s;
        _isLoading = false;
      });
    }, onError: (_) {
      if (mounted) setState(() => _isLoading = false);
    });
  }

  void _changeMonth(int delta) {
    setState(() {
      _month = DateTime(_month.year, _month.month + delta, 1);
      _schedule = null;
      _isLoading = true;
    });
    _resubscribe();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _vScroll.dispose();
    _vScrollLabels.dispose();
    _hScroll.dispose();
    super.dispose();
  }

  bool get _canEdit {
    final role = context.read<AuthProvider>().appUser?.role;
    return role == UserRole.instruktor || role == UserRole.administrator;
  }

  int get _daysInMonth => DateTime(_month.year, _month.month + 1, 0).day;

  List<GrafikSection> get _sections {
    final existing = {for (final s in _schedule?.sections ?? const <GrafikSection>[]) s.id: s};
    final teamIds = defaultTeamIds(line: _lineName ?? 'M1', wakacyjny: false);
    final teamSections = teamIds.map((id) {
      return existing[id] ?? GrafikSection(id: id, label: 'Drużyna $id');
    }).toList();
    // Rezerwa dzieli się na kilka niezależnych grup wg przypisania (np.
    // "Rezerwa A01", "Rezerwa A11/A23", "1/PM5") — te sekcje istnieją tylko
    // wtedy, gdy ktoś je ręcznie dodał albo zaimportował ze zdjęcia, w
    // przeciwieństwie do drużyn, których pełna lista jest zawsze znana.
    final reserveSections = (_schedule?.sections ?? const <GrafikSection>[]).where((s) => s.isReserve).toList()
      ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    return [...teamSections, ...reserveSections];
  }

  List<_DisplayRow> get _displayRows {
    final rows = <_DisplayRow>[];
    for (final section in _sections) {
      rows.add(_DisplayRow(section, null));
      for (final person in section.people) {
        rows.add(_DisplayRow(section, person));
      }
    }
    return rows;
  }

  Map<String, String> get _legend => _schedule?.hourLegend ?? const {};

  Future<void> _saveSections(List<GrafikSection> sections) async {
    final line = _lineName;
    if (line == null) return;
    final updated = MonthlySchedule(
      line: line,
      year: _month.year,
      month: _month.month,
      sections: sections,
      hourLegend: _legend,
    );
    setState(() => _schedule = updated);
    try {
      await _sync.save(updated);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nie udało się zapisać grafiku')),
      );
    }
  }

  Future<void> _saveLegend(Map<String, String> legend) async {
    final line = _lineName;
    if (line == null) return;
    final updated = MonthlySchedule(
      line: line,
      year: _month.year,
      month: _month.month,
      sections: _sections,
      hourLegend: legend,
    );
    setState(() => _schedule = updated);
    try {
      await _sync.save(updated);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nie udało się zapisać grafiku')),
      );
    }
  }

  Future<void> _editLegend() async {
    if (!_canEdit) return;
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => _LegendEditDialog(legend: _legend),
    );
    if (result == null) return;
    await _saveLegend(result);
  }

  Future<void> _editCell(GrafikSection section, GrafikPerson person, int day) async {
    if (!_canEdit) return;
    final current = person.cellsByDay[day] ?? const GrafikCell();
    final date = DateTime(_month.year, _month.month, day);
    final result = await showDialog<GrafikCell?>(
      context: context,
      builder: (dialogContext) =>
          _CellEditDialog(cell: current, day: day, date: date, rowLabel: person.name, legend: _legend),
    );
    if (!mounted || result == null) return;
    final newSections = _sections.map((s) {
      if (s.id != section.id) return s;
      return s.copyWithPeople(
        s.people.map((p) => p.id == person.id ? p.copyWithCell(day, result) : p).toList(),
      );
    }).toList();
    await _saveSections(newSections);
  }

  Future<void> _addPerson(GrafikSection section) async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Dodaj osobę — ${section.label}'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Imię i nazwisko'),
          onSubmitted: (v) => Navigator.pop(dialogContext, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Anuluj')),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('Dodaj'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    final id = '${DateTime.now().millisecondsSinceEpoch}_${section.people.length}';
    final newSections = _sections.map((s) {
      if (s.id != section.id) return s;
      return s.copyWithPeople([...s.people, GrafikPerson(id: id, name: name)]);
    }).toList();
    await _saveSections(newSections);
  }

  Future<void> _removePerson(GrafikSection section, GrafikPerson person) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Usunąć osobę?'),
        content: Text('Wiersz "${person.name}" (cały miesiąc) zostanie usunięty.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Anuluj')),
          TextButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Usuń')),
        ],
      ),
    );
    if (confirmed != true) return;
    final newSections = _sections.map((s) {
      if (s.id != section.id) return s;
      return s.copyWithPeople(s.people.where((p) => p.id != person.id).toList());
    }).toList();
    await _saveSections(newSections);
  }

  Future<void> _addReserveSection() async {
    final controller = TextEditingController();
    final label = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Dodaj grupę rezerwową'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Nazwa grupy',
            hintText: 'np. Rezerwa A01, Rezerwa A11/A23, albo samo "Rezerwa" (ogólna)',
          ),
          onSubmitted: (v) => Navigator.pop(dialogContext, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Anuluj')),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('Dodaj'),
          ),
        ],
      ),
    );
    if (label == null || label.isEmpty) return;
    final id = reserveSectionId(label);
    if (_sections.any((s) => s.id == id)) return; // już istnieje taka grupa
    final newSections = [..._sections, GrafikSection(id: id, label: label, isReserve: true)];
    await _saveSections(newSections);
  }

  Future<void> _removeReserveSection(GrafikSection section) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Usunąć grupę rezerwową?'),
        content: Text('Grupa "${section.label}" wraz ze wszystkimi osobami w niej zostanie usunięta.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Anuluj')),
          TextButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Usuń')),
        ],
      ),
    );
    if (confirmed != true) return;
    final newSections = _sections.where((s) => s.id != section.id).toList();
    await _saveSections(newSections);
  }

  Future<void> _importFromPhoto() async {
    final line = _lineName;
    if (line == null) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => GrafikPhotoImportScreen(line: line, year: _month.year, month: _month.month),
      ),
    );
    // Zapis w GrafikPhotoImportScreen idzie przez ten sam MonthlyScheduleSyncService.save,
    // więc _resubscribe() nie jest tu potrzebne — istniejący strumień watch() sam dostanie aktualizację.
  }

  @override
  Widget build(BuildContext context) {
    final rows = _displayRows;
    final days = List.generate(_daysInMonth, (i) => i + 1);
    final outline = Theme.of(context).colorScheme.outlineVariant;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: Row(
            children: [
              Expanded(
                child: Row(
                  children: _lines.map((line) {
                    final selected = line.id == _lineId;
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(line.name),
                        selected: selected,
                        onSelected: (_) => _selectLine(line),
                      ),
                    );
                  }).toList(),
                ),
              ),
              if (_canEdit)
                IconButton(
                  icon: const Icon(Icons.group_add_outlined),
                  tooltip: 'Dodaj grupę rezerwową',
                  onPressed: _addReserveSection,
                ),
              if (_canEdit)
                IconButton(
                  icon: const Icon(Icons.document_scanner_outlined),
                  tooltip: 'Import grafiku (zdjęcie lub plik)',
                  onPressed: _importFromPhoto,
                ),
              IconButton(icon: const Icon(Icons.chevron_left), onPressed: () => _changeMonth(-1)),
              SizedBox(
                width: 130,
                child: Text(
                  '${_monthNames[_month.month - 1]} ${_month.year}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              IconButton(icon: const Icon(Icons.chevron_right), onPressed: () => _changeMonth(1)),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: GestureDetector(
            onTap: _canEdit ? _editLegend : null,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    _legend.isEmpty
                        ? 'Godziny zmian wg kodu: brak (przepisz z legendy pod drużyną na papierze) · $_hourRangesLegend'
                        : 'Godziny zmian wg kodu: ${_legend.entries.map((e) => '${e.key} ${e.value}').join(' · ')}',
                    style: const TextStyle(fontSize: 10, color: Colors.grey),
                  ),
                ),
                if (_canEdit) const Icon(Icons.edit, size: 12, color: Colors.grey),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Wrap(
            spacing: 12,
            runSpacing: 2,
            children: [
              _legendDot(Colors.blue, 'dzień wolny'),
              _legendDot(Colors.amber, 'wolne za niedzielę/święto'),
              _legendDot(Colors.red, 'niedziela/święto'),
              _legendDot(Colors.green, 'sobota'),
            ],
          ),
        ),
        Expanded(
          child: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : _lineId == null
                  ? const Center(child: Text('Brak danych linii'))
                  : Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Kolumna etykiet — nieruchoma poziomo, przewijana
                          // pionowo w parze z siatką dni (patrz _vScroll /
                          // _vScrollLabels).
                          SizedBox(
                            width: _labelWidth,
                            child: Column(
                              children: [
                                SizedBox(height: _cellSize),
                                Expanded(
                                  // Domyślny pasek przewijania Fluttera na
                                  // web renderuje się na samej krawędzi tej
                                  // wąskiej kolumny — dokładnie tam, gdzie
                                  // są ikony dodaj/usuń, blokując kliknięcia.
                                  // Przewijanie samej kolumny etykiet i tak
                                  // nie jest potrzebne osobno — jest już
                                  // zsynchronizowane z siatką dni.
                                  child: ScrollConfiguration(
                                    behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
                                    child: ListView.builder(
                                      controller: _vScrollLabels,
                                      itemCount: rows.length,
                                      itemBuilder: (context, i) => _labelCell(rows[i], outline),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: SingleChildScrollView(
                              controller: _hScroll,
                              scrollDirection: Axis.horizontal,
                              child: SizedBox(
                                width: days.length * _cellSize,
                                child: Column(
                                  children: [
                                    SizedBox(
                                      height: _cellSize,
                                      child: Row(children: days.map((d) => _dayHeader(d, outline)).toList()),
                                    ),
                                    Expanded(
                                      child: ScrollConfiguration(
                                        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
                                        child: ListView.builder(
                                          controller: _vScroll,
                                          itemCount: rows.length,
                                          itemBuilder: (context, i) {
                                            final row = rows[i];
                                            if (row.isHeader) {
                                              return SizedBox(width: days.length * _cellSize, height: _rowHeight);
                                            }
                                            return SizedBox(
                                              height: _rowHeight,
                                              child: Row(
                                                children: days
                                                    .map((d) => _dataCell(row.section, row.person!, d, outline))
                                                    .toList(),
                                              ),
                                            );
                                          },
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
        ),
      ],
    );
  }

  Widget _legendDot(Color color, String label) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 10, height: 10, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 4),
          Text(label, style: const TextStyle(fontSize: 11)),
        ],
      );

  Widget _labelCell(_DisplayRow row, Color outline) {
    if (row.isHeader) {
      return Container(
        height: _rowHeight,
        alignment: Alignment.centerLeft,
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        padding: const EdgeInsets.only(left: 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                row.section.label,
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (_canEdit)
              GestureDetector(
                onTap: () => _addPerson(row.section),
                child: const Icon(Icons.person_add_alt, size: 14),
              ),
            if (_canEdit && row.section.isReserve) ...[
              const SizedBox(width: 6),
              GestureDetector(
                onTap: () => _removeReserveSection(row.section),
                child: const Icon(Icons.delete_outline, size: 14, color: Colors.grey),
              ),
            ],
          ],
        ),
      );
    }
    return Container(
      height: _rowHeight,
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.only(left: 8, right: 4),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: outline))),
      child: Row(
        children: [
          Expanded(
            child: Text(
              row.person!.name,
              style: const TextStyle(fontSize: 10),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (_canEdit)
            GestureDetector(
              onTap: () => _removePerson(row.section, row.person!),
              child: const Icon(Icons.close, size: 12, color: Colors.grey),
            ),
        ],
      ),
    );
  }

  Widget _dayHeader(int day, Color outline) {
    final date = DateTime(_month.year, _month.month, day);
    final red = isGrafikRedDay(date);
    final saturday = !red && isGrafikSaturday(date);
    return Container(
      width: _cellSize,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: red
            ? Colors.red.withValues(alpha: 0.12)
            : saturday
                ? Colors.green.withValues(alpha: 0.12)
                : null,
        border: Border(bottom: BorderSide(color: outline)),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            '$day',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color: red
                  ? Colors.red
                  : saturday
                      ? Colors.green[800]
                      : null,
            ),
          ),
          Text(_weekdayShort[date.weekday - 1], style: const TextStyle(fontSize: 8, color: Colors.grey)),
        ],
      ),
    );
  }

  Widget _dataCell(GrafikSection section, GrafikPerson person, int day, Color outline) {
    final cell = person.cellsByDay[day];
    final date = DateTime(_month.year, _month.month, day);
    Color? bg;
    String text = '';
    Color? textColor;
    if (cell != null && cell.dayOffType == GrafikDayOffType.wolne) {
      // Sam niebieski kolor wystarcza — bez litery "W" w komórce.
      bg = Colors.blue.withValues(alpha: 0.25);
    } else if (cell != null && cell.dayOffType == GrafikDayOffType.wolneZaSwieto) {
      // Sam żółty kolor wystarcza — bez liter "WŚ" w komórce.
      bg = Colors.amber.withValues(alpha: 0.3);
    } else {
      text = cell?.text ?? '';
      if (isGrafikRedDay(date)) {
        bg = Colors.red.withValues(alpha: 0.12);
        if (text.isNotEmpty) textColor = Colors.red;
      } else if (isGrafikSaturday(date)) {
        bg = Colors.green.withValues(alpha: 0.12);
        if (text.isNotEmpty) textColor = Colors.green[800];
      }
    }

    return GestureDetector(
      onTap: () => _editCell(section, person, day),
      child: Container(
        width: _cellSize,
        height: _rowHeight,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: bg,
          border: Border(bottom: BorderSide(color: outline), right: BorderSide(color: outline.withValues(alpha: 0.4))),
        ),
        child: Text(
          text,
          style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: textColor),
          maxLines: 1,
          overflow: TextOverflow.clip,
        ),
      ),
    );
  }
}

class _CellEditDialog extends StatefulWidget {
  final GrafikCell cell;
  final int day;
  final DateTime date;
  final String rowLabel;
  final Map<String, String> legend;

  const _CellEditDialog({
    required this.cell,
    required this.day,
    required this.date,
    required this.rowLabel,
    required this.legend,
  });

  @override
  State<_CellEditDialog> createState() => _CellEditDialogState();
}

class _CellEditDialogState extends State<_CellEditDialog> {
  late GrafikDayOffType _dayOffType = widget.cell.dayOffType;
  late final _textController = TextEditingController(text: widget.cell.text)..addListener(() => setState(() {}));

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  void _pickDayOff(GrafikDayOffType type) {
    setState(() {
      _dayOffType = _dayOffType == type ? GrafikDayOffType.none : type;
      if (_dayOffType != GrafikDayOffType.none) _textController.clear();
    });
  }

  void _quickFill(String value) {
    setState(() {
      _dayOffType = GrafikDayOffType.none;
      _textController.text = value;
    });
  }

  @override
  Widget build(BuildContext context) {
    final matchedHours = widget.legend[_textController.text.trim()];
    final quickPicks = {'1', '2', '3', ...widget.legend.keys}.toList();
    return AlertDialog(
      title: Text('${widget.rowLabel} — ${widget.day}.${widget.date.month}.${widget.date.year}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _textController,
              enabled: _dayOffType == GrafikDayOffType.none,
              decoration: const InputDecoration(
                labelText: 'Treść komórki',
                hintText: 'np. 1, 2/A1, 3/M1, UW, BHP',
                isDense: true,
              ),
              onChanged: (v) {
                if (v.isNotEmpty && _dayOffType != GrafikDayOffType.none) {
                  setState(() => _dayOffType = GrafikDayOffType.none);
                }
              },
            ),
            if (matchedHours != null) ...[
              const SizedBox(height: 4),
              Text('→ $matchedHours', style: const TextStyle(fontSize: 11, color: Colors.green)),
            ],
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: quickPicks.map((v) => ActionChip(label: Text(v), onPressed: () => _quickFill(v))).toList(),
            ),
            const SizedBox(height: 16),
            const Text('Dzień wolny', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('Wolne'),
                  selected: _dayOffType == GrafikDayOffType.wolne,
                  onSelected: (_) => _pickDayOff(GrafikDayOffType.wolne),
                ),
                ChoiceChip(
                  label: const Text('Wolne za niedzielę/święto'),
                  selected: _dayOffType == GrafikDayOffType.wolneZaSwieto,
                  onSelected: (_) => _pickDayOff(GrafikDayOffType.wolneZaSwieto),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, const GrafikCell()),
          child: const Text('Wyczyść'),
        ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            GrafikCell(dayOffType: _dayOffType, text: _textController.text.trim()),
          ),
          child: const Text('Zapisz'),
        ),
      ],
    );
  }
}

/// Edycja legendy "kod -> godziny", przepisywanej z paska pod każdą
/// drużyną na papierowym grafiku (np. "1  5:00-13:00", "2/A1  13:00-21:00")
/// — wspólnej dla całego miesiąca/linii (patrz MonthlySchedule.hourLegend).
class _LegendEditDialog extends StatefulWidget {
  final Map<String, String> legend;

  const _LegendEditDialog({required this.legend});

  @override
  State<_LegendEditDialog> createState() => _LegendEditDialogState();
}

class _LegendEditDialogState extends State<_LegendEditDialog> {
  late Map<String, String> _legend = Map.of(widget.legend);
  final _codeController = TextEditingController();
  final _hoursController = TextEditingController();

  @override
  void dispose() {
    _codeController.dispose();
    _hoursController.dispose();
    super.dispose();
  }

  void _add() {
    final code = _codeController.text.trim();
    final hours = _hoursController.text.trim();
    if (code.isEmpty || hours.isEmpty) return;
    setState(() {
      _legend = {..._legend, code: hours};
      _codeController.clear();
      _hoursController.clear();
    });
  }

  void _remove(String code) {
    setState(() {
      final next = Map.of(_legend);
      next.remove(code);
      _legend = next;
    });
  }

  @override
  Widget build(BuildContext context) {
    final entries = _legend.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    return AlertDialog(
      title: const Text('Godziny zmian wg kodu'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Przepisz z legendy pod każdą drużyną na papierowym grafiku, np. "1  5:00-13:00", "2/A1  13:00-21:00".',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
            const SizedBox(height: 12),
            if (entries.isEmpty)
              const Text('Brak wpisów', style: TextStyle(color: Colors.grey))
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: SingleChildScrollView(
                  child: Column(
                    children: entries
                        .map((e) => Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2),
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 60,
                                    child: Text(e.key, style: const TextStyle(fontWeight: FontWeight.bold)),
                                  ),
                                  Expanded(child: Text(e.value)),
                                  GestureDetector(
                                    onTap: () => _remove(e.key),
                                    child: const Icon(Icons.close, size: 16, color: Colors.grey),
                                  ),
                                ],
                              ),
                            ))
                        .toList(),
                  ),
                ),
              ),
            const Divider(height: 24),
            Row(
              children: [
                SizedBox(
                  width: 90,
                  child: TextField(
                    controller: _codeController,
                    decoration: const InputDecoration(labelText: 'Kod', hintText: '2/A1', isDense: true),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _hoursController,
                    decoration: const InputDecoration(labelText: 'Godziny', hintText: '13:00-21:00', isDense: true),
                    onSubmitted: (_) => _add(),
                  ),
                ),
                IconButton(icon: const Icon(Icons.add), onPressed: _add),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
        FilledButton(onPressed: () => Navigator.pop(context, _legend), child: const Text('Zapisz')),
      ],
    );
  }
}
