import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../data/repositories/shift_repository.dart';
import '../models/machinist_authorization.dart';
import '../providers/auth_provider.dart';

/// Nazwa linii w rekordach służb (Shift.lineName), dla typów, dla których da
/// się podpowiedzieć datę ostatniej jazdy na podstawie historii służb.
const _lineNameByType = {
  AuthorizationType.m1: 'M1',
  AuthorizationType.m2: 'M2',
};

/// Lista autoryzacji (linie/stacja/seria taboru) danej osoby z możliwością
/// dodania, szybkiego odświeżenia (dziś) i usunięcia — reużywana zarówno w
/// pełnym formularzu edycji konta (administrator), jak i w osobnym, węższym
/// ekranie dla instruktora (patrz AuthorizationEditScreen).
class AuthorizationsEditor extends StatelessWidget {
  final String userUid;
  final List<MachinistAuthorization> authorizations;
  final ValueChanged<List<MachinistAuthorization>> onChanged;

  const AuthorizationsEditor({
    super.key,
    required this.userUid,
    required this.authorizations,
    required this.onChanged,
  });

  String _currentUid(BuildContext context) => context.read<AuthProvider>().appUser?.uid ?? '';

  Future<void> _add(BuildContext context) async {
    final existingTypes = authorizations.map((a) => a.type).toSet();
    final result = await showDialog<MachinistAuthorization>(
      context: context,
      builder: (_) => _AddAuthorizationDialog(
        excludeTypes: existingTypes,
        updatedBy: _currentUid(context),
        userUid: userUid,
      ),
    );
    if (result != null) onChanged([...authorizations, result]);
  }

  void _remove(MachinistAuthorization authorization) {
    onChanged(authorizations.where((a) => a != authorization).toList());
  }

  /// Dotknięcie chipa: szybkie odświeżenie na dziś albo ręczne ustawienie
  /// dowolnej daty ostatniej jazdy (np. korekta administratora po fakcie).
  Future<void> _editDate(BuildContext context, MachinistAuthorization authorization) async {
    final choice = await showDialog<String>(
      context: context,
      builder: (_) => SimpleDialog(
        title: Text('${authorization.type.label} — ostatnia jazda'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'today'),
            child: const Text('Dziś'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'pick'),
            child: const Text('Wybierz inną datę'),
          ),
        ],
      ),
    );
    if (choice == null || !context.mounted) return;

    DateTime? newDate;
    if (choice == 'today') {
      newDate = DateTime.now();
    } else if (choice == 'pick') {
      newDate = await showDatePicker(
        context: context,
        initialDate: authorization.lastRideAt,
        firstDate: DateTime.now().subtract(const Duration(days: 3650)),
        lastDate: DateTime.now(),
      );
    }
    if (newDate == null || !context.mounted) return;

    final updated = MachinistAuthorization(
      type: authorization.type,
      lastRideAt: newDate,
      updatedBy: _currentUid(context),
    );
    onChanged([
      for (final a in authorizations)
        if (a == authorization) updated else a,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final dateFormat = DateFormat('dd.MM.yyyy');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Autoryzacje', style: TextStyle(fontWeight: FontWeight.w600)),
        const Padding(
          padding: EdgeInsets.only(top: 2, bottom: 8),
          child: Text(
            'Traci ważność po $authorizationValidityMonths miesiącach bez jazdy danym typem/linią. '
            'Dotknij chip, żeby ustawić datę ostatniej jazdy (dziś lub inną).',
            style: TextStyle(fontSize: 11, color: Colors.grey),
          ),
        ),
        if (authorizations.isEmpty)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text('Brak autoryzacji', style: TextStyle(color: Colors.grey)),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: authorizations.map((a) {
              final label = '${a.type.label} · jazda ${dateFormat.format(a.lastRideAt)}';
              return InputChip(
                label: Text(label),
                backgroundColor: a.isExpired ? Colors.red.withValues(alpha: 0.15) : null,
                side: a.isExpired ? const BorderSide(color: Colors.red) : null,
                onPressed: () => _editDate(context, a),
                onDeleted: () => _remove(a),
              );
            }).toList(),
          ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: authorizations.length >= AuthorizationType.values.length ? null : () => _add(context),
          icon: const Icon(Icons.add),
          label: const Text('Dodaj autoryzację'),
        ),
      ],
    );
  }
}

class _AddAuthorizationDialog extends StatefulWidget {
  final Set<AuthorizationType> excludeTypes;
  final String updatedBy;
  final String userUid;

  const _AddAuthorizationDialog({
    required this.excludeTypes,
    required this.updatedBy,
    required this.userUid,
  });

  @override
  State<_AddAuthorizationDialog> createState() => _AddAuthorizationDialogState();
}

class _AddAuthorizationDialogState extends State<_AddAuthorizationDialog> {
  final _shiftRepository = ShiftRepository();
  AuthorizationType? _type;
  DateTime _lastRideAt = DateTime.now();
  bool _lookingUpShift = false;

  Future<void> _onTypeChanged(AuthorizationType? type) async {
    setState(() => _type = type);
    final lineName = _lineNameByType[type];
    if (lineName == null) return;
    setState(() => _lookingUpShift = true);
    try {
      final shifts = await _shiftRepository.getShiftsForUser(widget.userUid);
      final onLine = shifts.where((s) => s.lineName == lineName && s.endedAt != null);
      if (onLine.isNotEmpty && mounted) {
        setState(() => _lastRideAt = onLine.first.endedAt!);
      }
    } catch (_) {
      // brak dostępu/sieci — zostaje domyślna data (dziś), użytkownik może ją poprawić ręcznie
    } finally {
      if (mounted) setState(() => _lookingUpShift = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final available = AuthorizationType.values.where((t) => !widget.excludeTypes.contains(t)).toList();
    final dateFormat = DateFormat('dd.MM.yyyy');

    return AlertDialog(
      title: const Text('Dodaj autoryzację'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DropdownButtonFormField<AuthorizationType>(
            decoration: const InputDecoration(labelText: 'Typ'),
            initialValue: _type,
            items: available.map((t) => DropdownMenuItem(value: t, child: Text(t.label))).toList(),
            onChanged: _onTypeChanged,
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  _lookingUpShift
                      ? 'Sprawdzam ostatnią służbę na tej linii...'
                      : 'Ostatnia jazda: ${dateFormat.format(_lastRideAt)}',
                ),
              ),
              TextButton(
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _lastRideAt,
                    firstDate: DateTime.now().subtract(const Duration(days: 3650)),
                    lastDate: DateTime.now(),
                  );
                  if (picked != null) setState(() => _lastRideAt = picked);
                },
                child: const Text('Zmień datę'),
              ),
            ],
          ),
          if (_lineNameByType.containsKey(_type))
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text(
                'Podpowiedziana z ostatniej zakończonej służby na tej linii (patrz Moje zmiany).',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
        FilledButton(
          onPressed: _type == null
              ? null
              : () => Navigator.pop(
                    context,
                    MachinistAuthorization(
                      type: _type!,
                      lastRideAt: _lastRideAt,
                      updatedBy: widget.updatedBy,
                    ),
                  ),
          child: const Text('Dodaj'),
        ),
      ],
    );
  }
}
