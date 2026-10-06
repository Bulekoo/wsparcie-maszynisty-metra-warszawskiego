import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/contact.dart';
import '../providers/auth_provider.dart';
import '../providers/directory_provider.dart';
import '../utils/evidence_number.dart';

/// Ręczne dodanie pojedynczego kontaktu do spisu telefonów — obok
/// hurtowego wgrywania pliku (patrz DirectoryUploadScreen), na wypadek
/// pojedynczej nowej osoby, bez potrzeby przygotowywania całego arkusza.
/// Ten sam formularz obsługuje też edycję istniejącego kontaktu — podaj
/// [existing], żeby pola były wypełnione i zapis poszedł przez
/// DirectoryProvider.updateContact zamiast addContact.
class AddContactScreen extends StatefulWidget {
  final Contact? existing;

  const AddContactScreen({super.key, this.existing});

  @override
  State<AddContactScreen> createState() => _AddContactScreenState();
}

class _AddContactScreenState extends State<AddContactScreen> {
  final _formKey = GlobalKey<FormState>();
  late final _lastNameController = TextEditingController(text: widget.existing?.lastName ?? '');
  late final _firstNameController = TextEditingController(text: widget.existing?.firstName ?? '');
  late final _evidenceNumberController =
      TextEditingController(text: widget.existing?.evidenceNumber ?? '');
  late final _driverNumberController = TextEditingController(text: widget.existing?.driverNumber ?? '');
  late final _driverStatusController = TextEditingController(text: widget.existing?.driverStatus ?? '');
  late final _mobileController = TextEditingController(text: widget.existing?.mobile ?? '');
  late final _secondaryPhoneController =
      TextEditingController(text: widget.existing?.secondaryPhone ?? '');

  bool get _isEditing => widget.existing != null;
  bool _isSaving = false;

  @override
  void dispose() {
    _lastNameController.dispose();
    _firstNameController.dispose();
    _evidenceNumberController.dispose();
    _driverNumberController.dispose();
    _driverStatusController.dispose();
    _mobileController.dispose();
    _secondaryPhoneController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _isSaving = true);

    final contact = Contact(
      lastName: _lastNameController.text.trim(),
      firstName: _firstNameController.text.trim(),
      // Ten sam format co z pliku operatora ('0123'), inaczej ręczny wpis
      // '123' byłby inną osobą niż '0123' z importu — patrz normalizeEvidenceNumber.
      evidenceNumber: normalizeEvidenceNumber(_evidenceNumberController.text),
      driverNumber: _driverNumberController.text.trim().isEmpty
          ? null
          : _driverNumberController.text.trim(),
      driverStatus: _driverStatusController.text.trim().isEmpty
          ? null
          : _driverStatusController.text.trim(),
      mobile: _mobileController.text.trim(),
      secondaryPhone:
          _secondaryPhoneController.text.trim().isEmpty ? null : _secondaryPhoneController.text.trim(),
    );

    final uid = context.read<AuthProvider>().appUser!.uid;
    final provider = context.read<DirectoryProvider>();
    final success = _isEditing
        ? await provider.updateContact(widget.existing!, contact, updatedByUid: uid)
        : await provider.addContact(contact, updatedByUid: uid);

    if (!mounted) return;
    setState(() => _isSaving = false);

    if (success) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_isEditing ? 'Kontakt zapisany' : 'Kontakt dodany')),
      );
      Navigator.pop(context, true);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(provider.errorMessage ?? 'Nie udało się zapisać kontaktu')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_isEditing ? 'Edytuj kontakt' : 'Nowy kontakt')),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: _lastNameController,
              decoration: const InputDecoration(labelText: 'Nazwisko'),
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Podaj nazwisko' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _firstNameController,
              decoration: const InputDecoration(labelText: 'Imię'),
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Podaj imię' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _evidenceNumberController,
              decoration: const InputDecoration(labelText: 'Nr ew. (numer służbowy)', counterText: ''),
              keyboardType: TextInputType.number,
              maxLength: 6,
              validator: (v) => (v == null || !RegExp(r'^\d{3,6}$').hasMatch(v.trim()))
                  ? 'Podaj 3–6 cyfr'
                  : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _driverNumberController,
              decoration: const InputDecoration(
                labelText: 'Nr M-sty (jeśli maszynista)',
                counterText: '',
              ),
              keyboardType: TextInputType.number,
              maxLength: 3,
              validator: (v) => (v == null || v.isEmpty || RegExp(r'^\d{3}$').hasMatch(v.trim()))
                  ? null
                  : 'Musi mieć 3 cyfry',
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _driverStatusController,
              decoration: const InputDecoration(
                labelText: 'Status kursanta (jeśli brak nr M-sty)',
                hintText: 'np. kursant od 11.05.2026',
              ),
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _mobileController,
              decoration: const InputDecoration(labelText: 'Telefon komórkowy', counterText: ''),
              keyboardType: TextInputType.phone,
              maxLength: 9,
              validator: (v) =>
                  (v == null || !RegExp(r'^\d{9}$').hasMatch(v.trim())) ? 'Podaj 9-cyfrowy numer' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _secondaryPhoneController,
              decoration: const InputDecoration(labelText: 'Telefon dodatkowy (opcjonalnie)', counterText: ''),
              keyboardType: TextInputType.phone,
              maxLength: 9,
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _isSaving ? null : _save,
              icon: const Icon(Icons.save),
              label: Text(_isSaving ? 'Zapisywanie...' : (_isEditing ? 'Zapisz zmiany' : 'Dodaj kontakt')),
            ),
          ],
        ),
      ),
    );
  }
}
