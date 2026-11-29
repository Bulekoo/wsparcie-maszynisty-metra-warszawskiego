import 'package:flutter/material.dart';

import '../../models/shift.dart';
import 'special_order_draft.dart';

Key activeShiftTileKey(String shiftId) => ValueKey('shift-$shiftId');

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
  /// Służby do wyboru (już zawężone do miejsca rozkazu). `null` = jeszcze
  /// się wczytują albo wczytanie się nie udało (patrz [error]).
  final List<Shift>? shifts;
  final String? error;
  final Shift? selected;
  final ValueChanged<Shift> onPick;
  final VoidCallback onClear;
  final VoidCallback onReload;
  final DateTime now;

  /// Nazwa miejsca do komunikatu „brak służb na …" (np. „linii M1").
  final String placeLabel;
  final bool enabled;

  const ActiveShiftPicker({
    super.key,
    required this.shifts,
    required this.error,
    required this.selected,
    required this.onPick,
    required this.onClear,
    required this.onReload,
    required this.now,
    required this.placeLabel,
    this.enabled = true,
  });

  @override
  State<ActiveShiftPicker> createState() => _ActiveShiftPickerState();
}

class _ActiveShiftPickerState extends State<ActiveShiftPicker> {
  String _query = '';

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
    final shifts = widget.shifts;
    if (shifts == null) {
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

    final selected = widget.selected;
    if (selected != null) {
      // Po wyborze lista się zwija: przy czterdziestu pociągach na linii
      // reszta formularza nie może być schowana pod długą listą.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ShiftTile(shift: selected, now: widget.now, selected: true, onTap: null),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: widget.enabled ? widget.onClear : null,
              icon: const Icon(Icons.swap_horiz),
              label: const Text('Zmień pociąg', style: TextStyle(fontSize: 16)),
            ),
          ),
        ],
      );
    }

    if (shifts.isEmpty) {
      return _Notice(
        icon: Icons.person_off_outlined,
        text: 'Brak aktywnych służb maszynistów na ${widget.placeLabel}. Rozkaz w aplikacji można wydać '
            'tylko maszyniście, który rozpoczął służbę.',
        actionLabel: 'Odśwież',
        onAction: widget.enabled ? widget.onReload : null,
      );
    }

    final query = _query.trim().toLowerCase();
    final visible = query.isEmpty
        ? shifts
        : [
            for (final s in shifts)
              if (shiftTrainLabel(s).toLowerCase().contains(query) || s.driverName.toLowerCase().contains(query)) s,
          ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: shifts.length > 6
                  ? TextField(
                      decoration: const InputDecoration(
                        labelText: 'Szukaj: obieg, pociąg lub nazwisko',
                        prefixIcon: Icon(Icons.search),
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (v) => setState(() => _query = v),
                    )
                  : Text('Aktywne służby: ${shifts.length}', style: const TextStyle(fontSize: 16)),
            ),
            IconButton(
              tooltip: 'Odśwież listę służb',
              icon: const Icon(Icons.refresh),
              onPressed: widget.enabled ? widget.onReload : null,
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (visible.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('Żadna aktywna służba nie pasuje do wyszukiwania.', style: TextStyle(fontSize: 16)),
          ),
        for (final shift in visible)
          _ShiftTile(
            key: activeShiftTileKey(shift.id),
            shift: shift,
            now: widget.now,
            selected: false,
            onTap: widget.enabled ? () => widget.onPick(shift) : null,
          ),
      ],
    );
  }
}

class _ShiftTile extends StatelessWidget {
  final Shift shift;
  final DateTime now;
  final bool selected;
  final VoidCallback? onTap;

  const _ShiftTile({super.key, required this.shift, required this.now, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = shiftTrainLabel(shift);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: selected ? scheme.primary : scheme.outlineVariant, width: selected ? 2 : 1),
      ),
      child: ListTile(
        minTileHeight: 64,
        onTap: onTap,
        leading: Icon(selected ? Icons.check_circle : Icons.directions_subway, color: selected ? scheme.primary : null),
        title: Text(
          label.isEmpty ? 'bez numeru pociągu' : label,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
        ),
        subtitle: Text(
          '${shift.driverName.isEmpty ? 'maszynista bez nazwiska' : shift.driverName} · '
          '${shift.lineName} · ${shiftSinceLabel(shift, now)}',
          style: const TextStyle(fontSize: 16),
        ),
        trailing: selected ? const Text('Adresat', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)) : null,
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
