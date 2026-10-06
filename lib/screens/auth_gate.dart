import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/auth_provider.dart';
import 'add_recovery_email_screen.dart';
import 'change_password_screen.dart';
import 'home_screen.dart';
import 'login_screen.dart';
import 'pending_approval_screen.dart';

class AuthGate extends StatelessWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();

    switch (auth.status) {
      case AuthStatus.loading:
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      case AuthStatus.error:
        return _AuthErrorScreen(auth: auth);
      case AuthStatus.signedOut:
        return const LoginScreen();
      case AuthStatus.signedIn:
        if (auth.appUser?.approved == false) {
          return const PendingApprovalScreen();
        }
        if (auth.appUser?.mustChangePassword == true) {
          return const ChangePasswordScreen(mandatory: true);
        }
        final appUser = auth.appUser;
        if (appUser != null && appUser.hasProvisionedLogin && appUser.recoveryEmail.isEmpty) {
          return const AddRecoveryEmailScreen();
        }
        return const HomeScreen();
    }
  }
}

/// Sesja Firebase jest, ale profilu nie dało się wczytać (patrz
/// AuthStatus.error) — dajemy wyjście inne niż zamknięcie karty: ponowienie
/// po odzyskaniu sieci albo wylogowanie na ekran logowania.
class _AuthErrorScreen extends StatelessWidget {
  final AuthProvider auth;

  const _AuthErrorScreen({required this.auth});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off, size: 64),
              const SizedBox(height: 16),
              Text(
                auth.errorMessage ?? 'Nie udało się wczytać danych konta.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: auth.retryLoad,
                icon: const Icon(Icons.refresh),
                label: const Text('Spróbuj ponownie'),
              ),
              TextButton(onPressed: auth.signOut, child: const Text('Wyloguj')),
            ],
          ),
        ),
      ),
    );
  }
}
