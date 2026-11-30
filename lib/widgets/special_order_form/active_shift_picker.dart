import 'package:flutter/material.dart';

import '../../models/shift.dart';
import 'special_order_draft.dart';

Key activeShiftTileKey(String shiftId) => ValueKey('shift-$shiftId');

/// Dopisek przy numerze pociągu, którego nie udało się wziąć z żywej płachty.
const kShiftTrainFromStartNote = 'wg rozpoczęcia służby — sprawdź';

/// „Służba od …" — sama godzina, gdy zaczęła się dziś; z datą, gdy wcześniej
/// (nocna zmiana), żeby „od 22:10" nie wyglądało na dzisiejszy wieczór.
String shiftSinceLabel(Shift shift, DateTime now) {
  final s = shift.startedAt;
  final sameDay = s.year == now.year && s.month == now.month && s.day == now.day;
  final time = formatOrderTime(s);
  return sameDay
      ? 'służba od $time'
      : 'służba od ${s.day.toString().padLeft(2, '0')}.${s.month.toString().padLeft(2, '0')} $time';
}

/// Wybór pociągu i adresata rozkazu z listy AKTYWNYCH służb.
///
/// Rozkaz w aplikacji ma sens tylko wtedy, gdy trafi do konkretnego
/// maszynisty, który właśnie prowadzi pociąg — dlatego adresata nie wpisuje
/// się ręcznie, tylko wskazuje służbę. Gdy listy nie ma (błąd odczytu albo
/// nikt nie jeździ), widget mówi to wprost i daje ponowić; nie ma tu drogi,
/// którą dałoby się wydać rozkaz „do nikogo".
class ActiveShiftPicker extends StatefulWidget {
  /// Służby do wyboru (już zawężone do miejsca rozkazu, z bieżącym numerem
  /// pociągu). `null` = jeszcze się wczytują albo wczytanie się nie udało
  /// (patrz [error]).
  final List<OrderRecipientCandidate>? candidates;
  final String? error;
  final OrderRecipientCandidate? selected;

  /// Trwa (ponowne) wczytywanie listy z serwera.
  final bool loading;

  /// Kiedy serwer ostatnio podał listę — wydający ma widzieć, jak stara jest
  /// lista, z której wskazuje adresata.
  final DateTime? loadedAt;
  final ValueChanged<OrderRecipientCandidate> onPick;
  final VoidCallback onClear;
  final VoidCallback onReload;
  final DateTime now;

  /// Nazwa miejsca do komunikatu „brak służb na …" (np. „linii M1").
  final String placeLabel;
  final bool enabled;

  const ActiveShiftPicker({
    super.key,
    required this.candidates,
    required this.error,
    required this.selected,
    required this.onPick,
    required this.onClear,
    required this.onReload,
    required this.now,
    required this.placeLabel,
    this.loading = false,
    this.loadedAt,
    this.enabled = true,
  });

  @override
  State<ActiveShiftPicker> createState() => _ActiveShiftPickerState();
}

class _ActiveShiftPickerState extends State<ActiveShiftPicker> {
  // Pole „Szukaj" znika z drzewa po wyborze służby i przy krótkiej liście, a
  // potem wraca. Bez kontrolera wracało PUSTE, podczas gdy zapamiętany filtr
  // działał dalej — dyspozytor widział jedną służbę i puste pole szukania, a
  // szukanego pociągu „nie było". Tekst filtra żyje więc w kontrolerze (pole
  // zawsze pokazuje to, co filtruje) i jest zerowany przy wyborze służby i
  // przy zmianie listy.
  final _search = TextEditingController();

  /// Pole szukania jest potrzebne dopiero przy dłuższej liście.
  static bool _searchable(List<OrderRecipientCandidate>? candidates) => (candidates?.length ?? 0) > 6;

  static List<String> _ids(List<OrderRecipientCandidate>? candidates) => [
        for (final c in candidates ?? const <OrderRecipientCandidate>[]) c.shift.id,
      ];

  @override
  void didUpdateWidget(ActiveShiftPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    final selectionChanged = oldWidget.selected?.shift.id != widget.selected?.shift.id;
    final before = _ids(oldWidget.candidates);
    final after = _ids(widget.candidates);
    final listChanged = before.length != after.length || !before.toSet().containsAll(after);
    if ((selectionChanged || listChanged) && _search.text.isNotEmpty) _search.clear();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Widget _loadedAt() {
    final at = widget.loadedAt;
    if (at == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        'Lista służb z serwera, godz. ${formatOrderTime(at)}',
        key: const ValueKey('shifts-loaded-at'),
        style: const TextStyle(fontSize: 16),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final error = widget.error;
    if (error != null) {
      return _Notice(
        icon: Icons.cloud_off,
        text: error,
        actionLabel: 'Ponów',
        onAction: widget.enabled ? widget.onReload : null,
        isError: true,
      );
    }

    final selected = widget.selected;
    if (selected != null) {
      // Po wyborze lista się zwija: przy czterdziestu pociągach na linii
      // reszta formularza nie może być schowana pod długą listą.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ShiftTile(candidate: selected, now: widget.now, selected: true, onTap: null),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton.icon(
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: widget.enabled ? widget.onClear : null,
                icon: const Icon(Icons.swap_horiz),
                label: const Text('Zmień pociąg', style: TextStyle(fontSize: 16)),
              ),
              TextButton.icon(
                key: const ValueKey('shifts-refresh-selected'),
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: widget.enabled && !widget.loading ? widget.onReload : null,
                icon: widget.loading
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.refresh),
                label: Text(
                  widget.loading ? 'Sprawdzam służby…' : 'Sprawdź służby',
                  style: const TextStyle(fontSize: 16),
                ),
              ),
            ],
          ),
          _loadedAt(),
        ],
      );
    }

    final candidates = widget.candidates;
    if (candidates == null || widget.loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Row(
          children: [
            SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3)),
            SizedBox(width: 16),
            Expanded(child: Text('Wczytuję aktywne służby…', style: TextStyle(fontSize: 16))),
          ],
        ),
      );
    }

    if (candidates.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Notice(
            icon: Icons.person_off_outlined,
            text: 'Brak aktywnych służb maszynistów na ${widget.placeLabel}. Rozkaz w aplikacji można wydać '
                'tylko maszyniście, który rozpoczął służbę.',
            actionLabel: 'Odśwież',
            onAction: widget.enabled ? widget.onReload : null,
          ),
          _loadedAt(),
        ],
      );
    }

    // Filtr działa wyłącznie wtedy, gdy pole szukania jest na ekranie —
    // niewidoczny filtr chowałby jeżdżący pociąg bez żadnego śladu.
    final searchable = _searchable(candidates);
    final query = searchable ? _search.text.trim().toLowerCase() : '';
    final visible = query.isEmpty
        ? candidates
        : [
            for (final c in candidates)
              if (c.trainLabel.toLowerCase().contains(query) || c.shift.driverName.toLowerCase().contains(query)) c,
          ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: searchable
                  ? TextField(
                      key: const ValueKey('shift-search'),
                      controller: _search,
                      style: const TextStyle(fontSize: 18),
                      decoration: InputDecoration(
                        labelText: 'Szukaj: obieg, pociąg lub nazwisko',
                        prefixIcon: const Icon(Icons.search),
                        border: const OutlineInputBorder(),
                        suffixIcon: query.isEmpty
                            ? null
                            : IconButton(
                                tooltip: 'Wyczyść szukanie',
                                icon: const Icon(Icons.clear),
                                onPressed: () => setState(_search.clear),
                              ),
                      ),
                      onChanged: (_) => setState(() {}),
                    )
                  : Text('Aktywne służby: ${candidates.length}', style: const TextStyle(fontSize: 16)),
            ),
            IconButton(
              tooltip: 'Odśwież listę służb',
              icon: const Icon(Icons.refresh),
              onPressed: widget.enabled ? widget.onReload : null,
            ),
          ],
        ),
        _loadedAt(),
        const SizedBox(height: 8),
        if (query.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              'Szukanie „${_search.text.trim()}": pokazano ${visible.length} z ${candidates.length} służb.',
              style: const TextStyle(fontSize: 16),
            ),
          ),
        if (visible.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('Żadna aktywna służba nie pasuje do wyszukiwania.', style: TextStyle(fontSize: 16)),
          ),
        for (final candidate in visible)
          _ShiftTile(
            key: activeShiftTileKey(candidate.shift.id),
            candidate: candidate,
            now: widget.now,
            selected: false,
            // Służby bez nazwiska nie da się wskazać — rozkaz musi mieć
            // adresata z nazwiska (kafel mówi, dlaczego jest nieaktywny).
            onTap: widget.enabled && candidate.hasDriverName ? () => widget.onPick(candidate) : null,
          ),
      ],
    );
  }
}

class _ShiftTile extends StatelessWidget {
  final OrderRecipientCandidate candidate;
  final DateTime now;
  final bool selected;
  final VoidCallback? onTap;

  const _ShiftTile({super.key, required this.candidate, required this.now, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shift = candidate.shift;
    final label = candidate.trainLabel;
    Widget note(IconData icon, String text, {Color? color}) => Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 20, color: color),
              const SizedBox(width: 6),
              Expanded(child: Text(text, style: TextStyle(fontSize: 16, color: color))),
            ],
          ),
        );
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: selected ? scheme.primary : scheme.outlineVariant, width: selected ? 2 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2, right: 12),
                  child: Icon(
                    selected ? Icons.check_circle : Icons.directions_subway,
                    color: selected ? scheme.primary : null,
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label.isEmpty ? 'bez numeru pociągu' : label,
                        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                      ),
                      // Nazwisko zawsze osobno i wyraźnie: to ono, a nie
                      // numer pociągu, mówi, kto dostanie rozkaz.
                      Text(
                        candidate.hasDriverName ? shift.driverName.trim() : 'maszynista bez nazwiska',
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                      ),
                      Text('${shift.lineName} · ${shiftSinceLabel(shift, now)}', style: const TextStyle(fontSize: 16)),
                      if (!candidate.trainFromRoster && label.isNotEmpty)
                        note(Icons.help_outline, 'Numer pociągu $kShiftTrainFromStartNote'),
                      if (candidate.hasDuplicateLabel)
                        note(
                          Icons.warning_amber_rounded,
                          'Tę samą etykietę $label ma też: ${candidate.sameLabelDrivers.join(', ')}. '
                          'Sprawdź nazwisko maszynisty.',
                          color: scheme.error,
                        ),
                      if (!candidate.hasDriverName)
                        note(
                          Icons.block,
                          'Służba bez nazwiska maszynisty — nie może być adresatem rozkazu.',
                          color: scheme.error,
                        ),
                    ],
                  ),
                ),
                if (selected)
                  const Padding(
                    padding: EdgeInsets.only(left: 8),
                    child: Text('Adresat', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  final IconData icon;
  final String text;
  final String actionLabel;
  final VoidCallback? onAction;
  final bool isError;

  const _Notice({
    required this.icon,
    required this.text,
    required this.actionLabel,
    required this.onAction,
    this.isError = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = isError ? scheme.error : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: color),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: color),
              const SizedBox(width: 12),
              Expanded(child: Text(text, style: const TextStyle(fontSize: 16))),
            ],
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: onAction,
            icon: const Icon(Icons.refresh),
            label: Text(actionLabel, style: const TextStyle(fontSize: 16)),
          ),
        ],
      ),
    );
  }
}
