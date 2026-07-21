import 'package:flutter/material.dart';

import '../models/user_role.dart';
import '../services/admin_service.dart';
import '../services/auth_service.dart';

class AdminUserEditScreen extends StatefulWidget {
  final AppUser user;

  const AdminUserEditScreen({super.key, required this.user});

  @override
  State<AdminUserEditScreen> createState() => _AdminUserEditScreenState();
}

class _AdminUserEditScreenState extends State<AdminUserEditScreen> {
  final _adminService = AdminService();
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _firstNameController;
  late final TextEditingController _lastNameController;
  late final TextEditingController _serviceNumberController;
  late final TextEditingController _licenseNumberController;
  late final TextEditingController _phoneNumberController;
  late UserRole _role;
  late bool _approved;
  bool _isSaving = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _firstNameController = TextEditingController(text: widget.user.firstName);
    _lastNameController = TextEditingController(text: widget.user.lastName);
    _serviceNumberController = TextEditingController(text: widget.user.serviceNumber);
    _licenseNumberController = TextEditingController(text: widget.user.licenseNumber);
    _phoneNumberController = TextEditingController(text: widget.user.phoneNumber);
    _role = widget.user.role;
    _approved = widget.user.approved;
  }

  @override
  void dispose() {
    _firstNameController.dispose();
    _lastNameController.dispose();
    _serviceNumberController.dispose();
    _licenseNumberController.dispose();
    _phoneNumberController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });
    try {
      await _adminService.updateUser(
        widget.user.uid,
        role: _role,
        firstName: _firstNameController.text.trim(),
        lastName: _lastNameController.text.trim(),
        serviceNumber: _serviceNumberController.text.trim(),
        licenseNumber: _licenseNumberController.text.trim(),
        phoneNumber: _phoneNumberController.text.trim(),
        approved: _approved,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Konto zaktualizowane')),
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      setState(() => _errorMessage = 'Nie udało się zapisać zmian');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.user.email)),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            DropdownButtonFormField<UserRole>(
              decoration: const InputDecoration(labelText: 'Rola'),
              initialValue: _role,
              items: UserRole.values
                  .map((r) => DropdownMenuItem(value: r, child: Text(r.label)))
                  .toList(),
              onChanged: (r) => setState(() => _role = r!),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Konto zatwierdzone'),
              subtitle: const Text('Wyłącz, by ponownie zablokować dostęp do aplikacji'),
              value: _approved,
              onChanged: (v) => setState(() => _approved = v),
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _firstNameController,
              decoration: const InputDecoration(labelText: 'Imię'),
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Podaj imię' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _lastNameController,
              decoration: const InputDecoration(labelText: 'Nazwisko'),
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Podaj nazwisko' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _serviceNumberController,
              decoration: const InputDecoration(labelText: 'Numer służbowy', counterText: ''),
              keyboardType: TextInputType.number,
              maxLength: 4,
              validator: (v) =>
                  (v == null || v.isEmpty || RegExp(r'^\d{4}$').hasMatch(v)) ? null : 'Musi mieć 4 cyfry',
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _licenseNumberController,
              decoration:
                  const InputDecoration(labelText: 'Numer prawa kierowania', counterText: ''),
              keyboardType: TextInputType.number,
              maxLength: 3,
              validator: (v) =>
                  (v == null || v.isEmpty || RegExp(r'^\d{3}$').hasMatch(v)) ? null : 'Musi mieć 3 cyfry',
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _phoneNumberController,
              decoration: const InputDecoration(labelText: 'Numer telefonu'),
              keyboardType: TextInputType.phone,
              validator: (v) => (v == null ||
                      v.isEmpty ||
                      RegExp(r'^\d{9}$').hasMatch(v.replaceAll(' ', '')))
                  ? null
                  : 'Podaj 9-cyfrowy numer',
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _isSaving ? null : _save,
              icon: const Icon(Icons.save),
              label: Text(_isSaving ? 'Zapisywanie...' : 'Zapisz'),
            ),
            if (_errorMessage != null) ...[
              const SizedBox(height: 16),
              Text(
                _errorMessage!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
