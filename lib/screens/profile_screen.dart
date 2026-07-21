import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/auth_provider.dart';
import '../providers/directory_provider.dart';
import 'change_password_screen.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _firstNameController;
  late final TextEditingController _lastNameController;
  late final TextEditingController _serviceNumberController;
  late final TextEditingController _licenseNumberController;
  late final TextEditingController _phoneNumberController;

  bool _phoneAutoFilled = false;
  bool _nameAutoFilledFromService = false;
  bool _licenseAutoFilledFromService = false;

  @override
  void initState() {
    super.initState();
    final appUser = context.read<AuthProvider>().appUser!;
    _firstNameController = TextEditingController(text: appUser.firstName);
    _lastNameController = TextEditingController(text: appUser.lastName);
    _serviceNumberController = TextEditingController(text: appUser.serviceNumber);
    _licenseNumberController = TextEditingController(text: appUser.licenseNumber);
    _phoneNumberController = TextEditingController(text: appUser.phoneNumber);

    _firstNameController.addListener(_tryAutoFillPhone);
    _lastNameController.addListener(_tryAutoFillPhone);
    _serviceNumberController.addListener(_tryAutoFillFromServiceNumber);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final directory = context.read<DirectoryProvider>();
      if (directory.contacts.isEmpty) {
        directory.loadContacts().then((_) {
          _tryAutoFillFromServiceNumber();
          _tryAutoFillPhone();
        });
      } else {
        _tryAutoFillFromServiceNumber();
        _tryAutoFillPhone();
      }
    });
  }

  /// Podkłada numer ze spisu telefonów, gdy pole telefonu jest puste, a imię
  /// i nazwisko pasują do wpisu w spisie. Maszynista może numer nadpisać.
  void _tryAutoFillPhone() {
    if (!mounted) return;
    if (_phoneNumberController.text.trim().isNotEmpty && !_phoneAutoFilled) return;
    final directory = context.read<DirectoryProvider>();
    final mobile = directory.findMobileByName(
      _firstNameController.text,
      _lastNameController.text,
    );
    if (mobile != null && _phoneNumberController.text != mobile) {
      setState(() {
        _phoneNumberController.text = mobile;
        _phoneAutoFilled = true;
      });
    } else if (mobile == null && _phoneAutoFilled) {
      setState(() {
        _phoneNumberController.text = '';
        _phoneAutoFilled = false;
      });
    }
  }

  /// Podkłada imię, nazwisko, numer prawa kierowania i telefon ze spisu
  /// telefonów, gdy numer służbowy pasuje do numeru ewidencyjnego w spisie.
  /// Pola wypełnione ręcznie przez maszynistę nie są nadpisywane.
  void _tryAutoFillFromServiceNumber() {
    if (!mounted) return;
    final directory = context.read<DirectoryProvider>();
    final contact = directory.findByEvidenceNumber(_serviceNumberController.text);

    if (contact == null) {
      if (_nameAutoFilledFromService || _licenseAutoFilledFromService) {
        setState(() {
          if (_nameAutoFilledFromService) {
            _firstNameController.text = '';
            _lastNameController.text = '';
            _nameAutoFilledFromService = false;
          }
          if (_licenseAutoFilledFromService) {
            _licenseNumberController.text = '';
            _licenseAutoFilledFromService = false;
          }
        });
      }
      return;
    }

    setState(() {
      if (_nameAutoFilledFromService ||
          (_firstNameController.text.trim().isEmpty && _lastNameController.text.trim().isEmpty)) {
        _firstNameController.text = contact.firstName;
        _lastNameController.text = contact.lastName;
        _nameAutoFilledFromService = true;
      }
      if (contact.driverNumber != null &&
          (_licenseAutoFilledFromService || _licenseNumberController.text.trim().isEmpty)) {
        _licenseNumberController.text = contact.driverNumber!;
        _licenseAutoFilledFromService = true;
      }
      if (_phoneAutoFilled || _phoneNumberController.text.trim().isEmpty) {
        _phoneNumberController.text = contact.mobile;
        _phoneAutoFilled = true;
      }
    });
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

  Future<void> _save(AuthProvider auth) async {
    if (!_formKey.currentState!.validate()) return;
    final success = await auth.updateProfile(
      firstName: _firstNameController.text.trim(),
      lastName: _lastNameController.text.trim(),
      serviceNumber: _serviceNumberController.text.trim(),
      licenseNumber: _licenseNumberController.text.trim(),
      phoneNumber: _phoneNumberController.text.trim(),
    );
    if (success && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Profil zapisany')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();

    return Scaffold(
      appBar: AppBar(title: const Text('Mój profil')),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              auth.appUser?.email ?? '',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.grey),
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _firstNameController,
              decoration: InputDecoration(
                labelText: 'Imię',
                helperText: _nameAutoFilledFromService
                    ? 'Podstawione ze spisu telefonów wg numeru służbowego — możesz zmienić'
                    : null,
              ),
              textCapitalization: TextCapitalization.words,
              onChanged: (_) => _nameAutoFilledFromService = false,
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Podaj imię' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _lastNameController,
              decoration: InputDecoration(
                labelText: 'Nazwisko',
                helperText: _nameAutoFilledFromService
                    ? 'Podstawione ze spisu telefonów wg numeru służbowego — możesz zmienić'
                    : null,
              ),
              textCapitalization: TextCapitalization.words,
              onChanged: (_) => _nameAutoFilledFromService = false,
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Podaj nazwisko' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _serviceNumberController,
              decoration: const InputDecoration(
                labelText: 'Numer służbowy',
                hintText: '4 cyfry — jeśli jest w spisie telefonów, podstawi dane',
                counterText: '',
              ),
              keyboardType: TextInputType.number,
              maxLength: 4,
              validator: (v) => (v == null || !RegExp(r'^\d{4}$').hasMatch(v))
                  ? 'Numer służbowy musi mieć dokładnie 4 cyfry'
                  : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _licenseNumberController,
              decoration: InputDecoration(
                labelText: 'Numer prawa kierowania',
                hintText: '3 cyfry',
                counterText: '',
                helperText: _licenseAutoFilledFromService
                    ? 'Podstawiony ze spisu telefonów wg numeru służbowego — możesz zmienić'
                    : null,
              ),
              keyboardType: TextInputType.number,
              maxLength: 3,
              onChanged: (_) => _licenseAutoFilledFromService = false,
              validator: (v) => (v == null || !RegExp(r'^\d{3}$').hasMatch(v))
                  ? 'Numer prawa kierowania musi mieć dokładnie 3 cyfry'
                  : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _phoneNumberController,
              decoration: InputDecoration(
                labelText: 'Numer telefonu',
                hintText: 'np. 600 100 200',
                helperText: _phoneAutoFilled
                    ? 'Numer podstawiony ze spisu telefonów — możesz go zmienić'
                    : null,
              ),
              keyboardType: TextInputType.phone,
              onChanged: (_) => _phoneAutoFilled = false,
              validator: (v) => (v == null || !RegExp(r'^\d{9}$').hasMatch(v.replaceAll(' ', '')))
                  ? 'Podaj 9-cyfrowy numer telefonu'
                  : null,
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: auth.isSubmitting ? null : () => _save(auth),
              icon: const Icon(Icons.save),
              label: Text(auth.isSubmitting ? 'Zapisywanie...' : 'Zapisz'),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ChangePasswordScreen()),
              ),
              icon: const Icon(Icons.lock_reset),
              label: const Text('Zmień hasło'),
            ),
            if (auth.errorMessage != null) ...[
              const SizedBox(height: 16),
              Text(
                auth.errorMessage!,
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
