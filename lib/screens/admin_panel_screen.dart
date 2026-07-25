import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/app_settings_service.dart';
import 'admin_beacon_registration_screen.dart';
import 'admin_motion_monitoring_screen.dart';
import 'admin_provision_accounts_screen.dart';
import 'admin_szlak_travel_times_screen.dart';
import 'admin_users_screen.dart';
import 'directory_screen.dart';
import 'roster_automation_settings_screen.dart';
import 'roster_screen.dart';

class AdminPanelScreen extends StatelessWidget {
  const AdminPanelScreen({super.key});

  Future<void> _openNotificationSettings(BuildContext context) async {
    final service = AppSettingsService();
    final current = await service.getAuthorizationWarningDays();
    if (!context.mounted) return;
    final selected = await showDialog<int>(
      context: context,
      builder: (_) => _AuthorizationWarningDaysDialog(initial: current),
    );
    if (selected == null) return;
    await service.setAuthorizationWarningDays(selected);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Ostrzeżenie: $selected dni przed wygaśnięciem autoryzacji')),
      );
    }
  }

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
              leading: const Icon(Icons.notifications_active),
              title: const Text('Powiadomienia o autoryzacjach'),
              subtitle: const Text('Ile dni przed wygaśnięciem ostrzegać maszynistę'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _openNotificationSettings(context),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.sync_alt),
              title: const Text('Automatyczny przydział obiegów'),
              subtitle: const Text(
                'Okres wakacyjny i tabelki zamian obiegów dla drużyn 1-13',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const RosterAutomationSettingsScreen()),
              ),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.monitor_heart_outlined),
              title: const Text('Monitoring auto-wykrywania odjazdu'),
              subtitle: const Text('Historia auto-wykryć i podgląd czujnika na żywo (eksperymentalne)'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const AdminMotionMonitoringScreen()),
              ),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.timer_outlined),
              title: const Text('Czasy przejazdu między stacjami'),
              subtitle: const Text(
                'Steruje blokadą ponownego auto-wykrycia odjazdu po każdym szlaku (eksperymentalne)',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const AdminSzlakTravelTimesScreen()),
              ),
            ),
          ),
          if (!kIsWeb)
            Card(
              child: ListTile(
                leading: const Icon(Icons.bluetooth_searching),
                title: const Text('Beacony BLE stacji'),
                subtitle: const Text('Rejestracja nadajników po stacjach/torach (eksperymentalne, tylko natywnie)'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const AdminBeaconRegistrationScreen()),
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

class _AuthorizationWarningDaysDialog extends StatefulWidget {
  final int initial;

  const _AuthorizationWarningDaysDialog({required this.initial});

  @override
  State<_AuthorizationWarningDaysDialog> createState() => _AuthorizationWarningDaysDialogState();
}

class _AuthorizationWarningDaysDialogState extends State<_AuthorizationWarningDaysDialog> {
  late int _selected = widget.initial;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Powiadomienia o kończącej się autoryzacji'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Ile dni przed wygaśnięciem ostrzegać maszynistę (baner na ekranie głównym i powiadomienie)?'),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: AppSettingsService.authorizationWarningDayOptions.map((d) {
              return ChoiceChip(
                label: Text('$d dni'),
                selected: _selected == d,
                onSelected: (_) => setState(() => _selected = d),
              );
            }).toList(),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
        FilledButton(
          onPressed: () => Navigator.pop(context, _selected),
          child: const Text('Zapisz'),
        ),
      ],
    );
  }
}
