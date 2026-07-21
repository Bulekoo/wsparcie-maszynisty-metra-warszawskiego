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
