import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/incident.dart';
import '../providers/auth_provider.dart';
import '../providers/incident_provider.dart';
import '../providers/shift_provider.dart';

class IncidentFormScreen extends StatefulWidget {
  const IncidentFormScreen({super.key});

  @override
  State<IncidentFormScreen> createState() => _IncidentFormScreenState();
}

class _IncidentFormScreenState extends State<IncidentFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _locationController = TextEditingController();
  final _descriptionController = TextEditingController();
  IncidentCategory _category = IncidentCategory.technical;
  IncidentSeverity _severity = IncidentSeverity.low;
  bool _isSaving = false;

  @override
  void dispose() {
    _locationController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _isSaving = true);

    final incident = Incident(
      timestamp: DateTime.now(),
      category: _category,
      severity: _severity,
      location: _locationController.text.trim(),
      description: _descriptionController.text.trim(),
      shiftId: context.read<ShiftProvider>().activeShift?.id,
    );

    final appUser = context.read<AuthProvider>().appUser;
    await context.read<IncidentProvider>().addIncident(
          incident,
          reporterId: appUser?.uid,
          reporterName: appUser?.hasProfileData == true ? appUser!.displayName : appUser?.email,
        );

    if (!mounted) return;
    setState(() => _isSaving = false);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Zgłoszenie zapisane')),
    );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Zgłoś usterkę / incydent')),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            DropdownButtonFormField<IncidentCategory>(
              decoration: const InputDecoration(labelText: 'Kategoria'),
              initialValue: _category,
              items: IncidentCategory.values
                  .map((c) => DropdownMenuItem(value: c, child: Text(c.label)))
                  .toList(),
              onChanged: (value) => setState(() => _category = value!),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<IncidentSeverity>(
              decoration: const InputDecoration(labelText: 'Priorytet'),
              initialValue: _severity,
              items: IncidentSeverity.values
                  .map((s) => DropdownMenuItem(value: s, child: Text(s.label)))
                  .toList(),
              onChanged: (value) => setState(() => _severity = value!),
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _locationController,
              decoration: const InputDecoration(
                labelText: 'Lokalizacja (linia, przystanek, km)',
              ),
              validator: (value) =>
                  (value == null || value.trim().isEmpty) ? 'Podaj lokalizację' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _descriptionController,
              decoration: const InputDecoration(labelText: 'Opis zdarzenia'),
              maxLines: 5,
              validator: (value) =>
                  (value == null || value.trim().isEmpty) ? 'Podaj opis' : null,
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _isSaving ? null : _submit,
              icon: const Icon(Icons.save),
              label: Text(_isSaving ? 'Zapisywanie...' : 'Zapisz zgłoszenie'),
            ),
          ],
        ),
      ),
    );
  }
}
