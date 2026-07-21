import 'package:flutter/material.dart';

import 'admin_provision_accounts_screen.dart';
import 'admin_users_screen.dart';
import 'directory_screen.dart';
import 'roster_screen.dart';

class AdminPanelScreen extends StatelessWidget {
  const AdminPanelScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Panel administratora')),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Card(
            child: ListTile(
              leading: const Icon(Icons.manage_accounts),
              title: const Text('Konta użytkowników'),
              subtitle: const Text('Przegląd i edycja roli oraz danych profilu'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const AdminUsersScreen()),
              ),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.person_add),
              title: const Text('Zakładanie kont z listy kontaktów'),
              subtitle: const Text(
                'Utwórz login (numer służbowy) i hasło tymczasowe dla osób ze spisu telefonów',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const AdminProvisionAccountsScreen()),
              ),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.contact_phone),
              title: const Text('Spis telefonów'),
              subtitle: const Text('Podgląd i wgrywanie aktualizacji listy kontaktów'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const DirectoryScreen()),
              ),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.event_note),
              title: const Text('Grafiki'),
              subtitle: const Text('Dodawanie i usuwanie zdjęć/plików grafiku służb'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const RosterScreen()),
              ),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.schedule),
              title: const Text('Rozkłady jazdy i tabelki nocne'),
              subtitle: const Text(
                'Aktualizacje rozkładów wymagają przetworzenia poza aplikacją — '
                'prześlij nowy plik do osoby technicznie utrzymującej aplikację.',
              ),
              enabled: false,
            ),
          ),
        ],
      ),
    );
  }
}
