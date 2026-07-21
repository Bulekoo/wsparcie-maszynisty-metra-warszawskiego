import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/auth_provider.dart';

/// Ekran blokujący dostęp do aplikacji, dopóki administrator nie zatwierdzi
/// nowo zarejestrowanego konta.
class PendingApprovalScreen extends StatelessWidget {
  const PendingApprovalScreen({super.key});

  Future<void> _refresh(BuildContext context) async {
    final auth = context.read<AuthProvider>();
    final refreshed = await auth.refreshAppUser();
    if (!context.mounted) return;
    if (!refreshed) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Konto wciąż oczekuje na zatwierdzenie')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();

    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.hourglass_top, size: 64, color: Colors.amber),
              const SizedBox(height: 24),
              const Text(
                'Konto oczekuje na zatwierdzenie',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              Text(
                'Twoje konto (${auth.appUser?.email ?? ''}) zostało utworzone, ale '
                'administrator musi jeszcze przyznać dostęp do aplikacji. '
                'Spróbuj ponownie później.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.grey),
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: () => _refresh(context),
                icon: const Icon(Icons.refresh),
                label: const Text('Sprawdź ponownie'),
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () => auth.signOut(),
                icon: const Icon(Icons.logout),
                label: const Text('Wyloguj'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
