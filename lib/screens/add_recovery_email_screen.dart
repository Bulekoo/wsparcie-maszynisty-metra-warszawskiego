import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/auth_provider.dart';

/// Pokazywany przez AuthGate kontom założonym przez administratora z listy
/// kontaktów (logują się numerem służbowym, bez prawdziwego e-maila) —
/// dopóki właściciel nie poda swojego adresu, przypomnienie hasła nie ma
/// dokąd wysłać linku. Samo dodanie e-maila (bez czekania na kliknięcie
/// linku potwierdzającego) już odblokowuje dalsze korzystanie z aplikacji —
/// weryfikacja może poczekać, aż będzie zasięg.
class AddRecoveryEmailScreen extends StatefulWidget {
  const AddRecoveryEmailScreen({super.key});

  @override
  State<AddRecoveryEmailScreen> createState() => _AddRecoveryEmailScreenState();
}

class _AddRecoveryEmailScreenState extends State<AddRecoveryEmailScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();

  @override
  void dispose() {
    _emailController.dispose();
    super.dispose();
  }

  Future<void> _submit(AuthProvider auth) async {
    if (!_formKey.currentState!.validate()) return;
    final success = await auth.addRecoveryEmail(_emailController.text.trim());
    if (success && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Zapisano. Wysłaliśmy link potwierdzający — kliknij go, gdy będziesz mieć zasięg.',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();

    return PopScope(
      canPop: false,
      child: Scaffold(
        appBar: AppBar(title: const Text('Dodaj e-mail'), automaticallyImplyLeading: false),
        body: Form(
          key: _formKey,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.amber),
                ),
                child: const Text(
                  'To konto loguje się numerem służbowym, bez prawdziwego e-maila. '
                  'Podaj swój adres, żeby móc odzyskać dostęp, jeśli kiedyś zapomnisz hasła.',
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _emailController,
                decoration: const InputDecoration(labelText: 'Twój e-mail'),
                keyboardType: TextInputType.emailAddress,
                validator: (v) {
                  final value = v?.trim() ?? '';
                  if (value.isEmpty) return 'Podaj e-mail';
                  if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(value)) {
                    return 'Nieprawidłowy adres e-mail';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: auth.isSubmitting ? null : () => _submit(auth),
                child: Text(auth.isSubmitting ? 'Zapisywanie...' : 'Zapisz i przejdź dalej'),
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
      ),
    );
  }
}
