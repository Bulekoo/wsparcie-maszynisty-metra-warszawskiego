import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/auth_provider.dart';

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

  @override
  void initState() {
    super.initState();
    final appUser = context.read<AuthProvider>().appUser!;
    _firstNameController = TextEditingController(text: appUser.firstName);
    _lastNameController = TextEditingController(text: appUser.lastName);
    _serviceNumberController = TextEditingController(text: appUser.serviceNumber);
    _licenseNumberController = TextEditingController(text: appUser.licenseNumber);
    _phoneNumberController = TextEditingController(text: appUser.phoneNumber);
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
              decoration: const InputDecoration(labelText: 'Imię'),
              textCapitalization: TextCapitalization.words,
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Podaj imię' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _lastNameController,
              decoration: const InputDecoration(labelText: 'Nazwisko'),
              textCapitalization: TextCapitalization.words,
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Podaj nazwisko' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _serviceNumberController,
              decoration: const InputDecoration(
                labelText: 'Numer służbowy',
                hintText: '4 cyfry',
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
              decoration: const InputDecoration(
                labelText: 'Numer prawa kierowania',
                hintText: '3 cyfry',
                counterText: '',
              ),
              keyboardType: TextInputType.number,
              maxLength: 3,
              validator: (v) => (v == null || !RegExp(r'^\d{3}$').hasMatch(v))
                  ? 'Numer prawa kierowania musi mieć dokładnie 3 cyfry'
                  : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _phoneNumberController,
              decoration: const InputDecoration(
                labelText: 'Numer telefonu',
                hintText: 'np. 600 100 200',
              ),
              keyboardType: TextInputType.phone,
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
