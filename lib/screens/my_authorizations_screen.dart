import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/machinist_authorization.dart';
import '../providers/auth_provider.dart';

/// Podgląd WŁASNYCH autoryzacji, bez możliwości edycji — dostępny dla
/// każdego zatwierdzonego konta (maszynista wzwyż), w przeciwieństwie do
/// AuthorizationsScreen, który zarządza autoryzacjami wszystkich i jest
/// dostępny tylko instruktorowi/administratorowi.
class MyAuthorizationsScreen extends StatelessWidget {
  const MyAuthorizationsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final appUser = context.watch<AuthProvider>().appUser;
    final authorizations = List.of(appUser?.authorizations ?? const <MachinistAuthorization>[])
      ..sort((a, b) => a.expiresAt.compareTo(b.expiresAt));
    final dateFormat = DateFormat('dd.MM.yyyy');

    return Scaffold(
      appBar: AppBar(title: const Text('Moje autoryzacje')),
      body: authorizations.isEmpty
          ? const Center(child: Text('Brak przypisanych autoryzacji'))
          : ListView.separated(
              padding: const EdgeInsets.all(12),
              itemCount: authorizations.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                final a = authorizations[index];
                final daysLeft = a.expiresAt.difference(DateTime.now()).inDays;
                final Color color;
                final String status;
                if (a.isExpired) {
                  color = Colors.red;
                  status = 'Wygasła ${-daysLeft} dni temu';
                } else if (daysLeft <= 14) {
                  color = Colors.orange;
                  status = 'Wygasa za $daysLeft dni';
                } else {
                  color = Colors.green;
                  status = 'Ważna';
                }
                return Card(
                  child: ListTile(
                    leading: Icon(Icons.verified_user, color: color),
                    title: Text(a.type.label),
                    subtitle: Text(
                      'Ostatnia jazda: ${dateFormat.format(a.lastRideAt)} · '
                      'Ważna do ${dateFormat.format(a.expiresAt)}',
                    ),
                    trailing: Text(
                      status,
                      style: TextStyle(color: color, fontWeight: FontWeight.w600),
                    ),
                  ),
                );
              },
            ),
    );
  }
}
