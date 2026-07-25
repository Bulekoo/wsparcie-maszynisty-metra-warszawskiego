import 'package:flutter/material.dart';

import '../models/incident.dart';

/// Formularz edycji zgłoszenia ograniczony do priorytetu i opisu (patrz
/// [Incident.copyWithEdits]) — lokalizacja, rodzaj i skład to fakty ustalone
/// w momencie zgłoszenia; przy pomyłce w nich prościej usunąć zgłoszenie i
/// zgłosić ponownie niż ryzykować niespójny stan (np. rodzaj zmieniony na
/// "wypadek z pasażerem" przy wciąż wypełnionych polach składu).
Future<Incident?> showIncidentEditDialog(BuildContext context, Incident incident) {
  return showDialog<Incident>(
    context: context,
    builder: (context) => _IncidentEditDialog(incident: incident),
  );
}

class _IncidentEditDialog extends StatefulWidget {
  final Incident incident;

  const _IncidentEditDialog({required this.incident});

  @override
  State<_IncidentEditDialog> createState() => _IncidentEditDialogState();
}

class _IncidentEditDialogState extends State<_IncidentEditDialog> {
  late IncidentSeverity _severity;
  late final TextEditingController _descriptionController;

  @override
  void initState() {
    super.initState();
    _severity = widget.incident.severity;
    _descriptionController = TextEditingController(text: widget.incident.description);
  }

  @override
  void dispose() {
    _descriptionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edytuj zgłoszenie'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DropdownButtonFormField<IncidentSeverity>(
              decoration: const InputDecoration(labelText: 'Priorytet'),
              initialValue: _severity,
              items: IncidentSeverity.values
                  .map((s) => DropdownMenuItem(value: s, child: Text(s.label)))
                  .toList(),
              onChanged: (value) => setState(() => _severity = value!),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _descriptionController,
              decoration: const InputDecoration(labelText: 'Opis zdarzenia'),
              maxLines: 5,
              maxLength: 300,
              autofocus: true,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
        FilledButton(
          onPressed: () {
            final description = _descriptionController.text.trim();
            if (description.isEmpty) return;
            Navigator.pop(
              context,
              widget.incident.copyWithEdits(severity: _severity, description: description),
            );
          },
          child: const Text('Zapisz'),
        ),
      ],
    );
  }
}
