import 'package:flutter/material.dart';

import '../models/machinist_authorization.dart';
import '../models/user_role.dart';
import '../services/admin_service.dart';
import '../services/auth_service.dart';
import '../widgets/authorizations_editor.dart';

class AdminUserEditScreen extends StatefulWidget {
  final AppUser user;

  const AdminUserEditScreen({super.key, required this.user});

  @override
  State<AdminUserEditScreen> createState() => _AdminUserEditScreenState();
}

class _AdminUserEditScreenState extends State<AdminUserEditScreen> {
  final _adminService = AdminService();
  final _authService = AuthService();
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _firstNameController;
  late final TextEditingController _lastNameController;
  late final TextEditingController _serviceNumberController;
  late final TextEditingController _licenseNumberController;
  late final TextEditingController _phoneNumberController;
  late UserRole _role;
  late bool _approved;
  late bool _isBetaTester;
  late bool _canUseBreakPlanner;
  late List<MachinistAuthorization> _authorizations;
  bool _isSaving = false;
  bool _isDeleting = false;
  String? _errorMessage;

  bool get _isOwnAccount => _authService.currentUser?.uid == widget.user.uid;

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
    _isBetaTester = widget.user.isBetaTester;
    _canUseBreakPlanner = widget.user.canUseBreakPlanner;
    _authorizations = List.of(widget.user.authorizations);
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
        isBetaTester: _isBetaTester,
        canUseBreakPlanner: _canUseBreakPlanner,
      );
      await _adminService.updateAuthorizations(widget.user.uid, _authorizations);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Konto zaktualizowane')),
        );
        Navigator.pop(context, true);
      }
    } on ServiceNumberTakenException catch (e) {
      setState(() => _errorMessage = e.toString());
    } catch (e) {
      setState(() => _errorMessage = 'Nie udało się zapisać zmian');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _confirmDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Usunąć konto?'),
        content: Text(
          'Konto ${widget.user.hasProfileData ? widget.user.displayName : widget.user.email} '
          'zostanie trwale usunięte z aplikacji — utraci dostęp i wszystkie dane profilu '
          '(imię, numer służbowy, numer maszynisty, telefon). Tej operacji nie można cofnąć.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Anuluj')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Usuń'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() {
      _isDeleting = true;
      _errorMessage = null;
    });
    try {
      await _adminService.deleteUser(widget.user);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Konto usunięte')),
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      setState(() => _errorMessage = 'Nie udało się usunąć konta');
    } finally {
      if (mounted) setState(() => _isDeleting = false);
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
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Beta tester'),
              subtitle: const Text(
                'Daje dostęp do funkcji eksperymentalnych (np. auto-wykrywanie '
                'odjazdu na Zegarze punktualności) bez nadawania roli administratora',
              ),
              value: _isBetaTester,
              onChanged: (v) => setState(() => _isBetaTester = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Dostęp do generatora przerw'),
              subtitle: const Text(
                'Instruktorzy i administratorzy mają dostęp zawsze — włącz, by dać go '
                'też tej osobie mimo innej roli',
              ),
              value: _canUseBreakPlanner,
              onChanged: (v) => setState(() => _canUseBreakPlanner = v),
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
              decoration: const InputDecoration(labelText: 'Numer telefonu', counterText: ''),
              keyboardType: TextInputType.phone,
              maxLength: 9,
              validator: (v) =>
                  (v == null || v.isEmpty || RegExp(r'^\d{9}$').hasMatch(v)) ? null : 'Podaj 9-cyfrowy numer',
            ),
            const SizedBox(height: 24),
            AuthorizationsEditor(
              userUid: widget.user.uid,
              authorizations: _authorizations,
              onChanged: (list) => setState(() => _authorizations = list),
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
            const SizedBox(height: 32),
            const Divider(),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
              onPressed: (_isDeleting || _isOwnAccount) ? null : _confirmDelete,
              icon: const Icon(Icons.delete_forever),
              label: Text(_isDeleting ? 'Usuwanie...' : 'Usuń konto'),
            ),
            if (_isOwnAccount) ...[
              const SizedBox(height: 8),
              const Text(
                'Nie możesz usunąć własnego konta',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
