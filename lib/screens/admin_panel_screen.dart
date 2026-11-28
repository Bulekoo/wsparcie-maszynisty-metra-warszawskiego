import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/admin_service.dart';
import '../services/app_settings_service.dart';
import 'admin_beacon_registration_screen.dart';
import 'admin_motion_monitoring_screen.dart';
import 'admin_provision_accounts_screen.dart';
import 'admin_reference_profiles_screen.dart';
import 'admin_szlak_travel_times_screen.dart';
import 'admin_team_shift_hours_screen.dart';
import 'admin_users_screen.dart';
import 'directory_screen.dart';
import 'metro_geometry_map_screen.dart';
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
        SnackBar(
          content: Text(
            'Ostrzeżenie: $selected dni przed wygaśnięciem autoryzacji',
          ),
        ),
      );
    }
  }

  /// Jednorazowe przemapowanie autoryzacji wszystkich kont ze starego
  /// schematu na nowy (patrz AdminService.migrateLegacyAuthorizations) —
  /// bezpieczne do ponownego uruchomienia, ale dotyczy KAŻDEGO konta naraz,
  /// więc wymaga jawnego, itemizowanego potwierdzenia zamiast zwykłego
  /// "czy na pewno".
  Future<void> _migrateAuthorizations(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Migracja autoryzacji do nowego schematu'),
        content: const Text(
          'Jednorazowo przemapuje autoryzacje WSZYSTKICH kont:\n\n'
          '• STP, Seria81 — bez zmian\n'
          '• Metropolis → Alstom\n'
          '• Inspiro → Siemens M1 i Siemens M2 (obie)\n'
          '• Skoda → Skoda M1 i Skoda M2 (obie)\n'
          '• Linia M1 / Linia M2 (ogólne) — trwale usunięte, zastąpione nowymi kategoriami\n\n'
          'Bezpieczne do ponownego uruchomienia — po pierwszym udanym przebiegu kolejne '
          'przebiegi nic już nie zmienią.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Anuluj'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Uruchom'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 16),
            Expanded(child: Text('Migruję...')),
          ],
        ),
      ),
    );

    try {
      final count = await AdminService().migrateLegacyAuthorizations();
      if (!context.mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Zaktualizowano $count kont')));
    } catch (e) {
      if (!context.mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Błąd migracji: $e')));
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
              subtitle: const Text(
                'Stanowiska, uprawnienia, administratorzy i dane profilu',
              ),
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
                'Utwórz login (numer służbowy) i hasło tymczasowe dla osób ze spisu telefonów — '
                'z wybranym stanowiskiem',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const AdminProvisionAccountsScreen(),
                ),
              ),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.contact_phone),
              title: const Text('Spis telefonów'),
              subtitle: const Text(
                'Podgląd i wgrywanie aktualizacji listy kontaktów',
              ),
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
              subtitle: const Text(
                'Dodawanie i usuwanie zdjęć/plików grafiku służb',
              ),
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
              subtitle: const Text(
                'Ile dni przed wygaśnięciem ostrzegać maszynistę',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _openNotificationSettings(context),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.published_with_changes),
              title: const Text('Migracja autoryzacji do nowego schematu'),
              subtitle: const Text(
                'Jednorazowe przemapowanie starych autoryzacji (M1/M2/Metropolis/Inspiro/Skoda) '
                'na nowe kategorie tabor+linia — bezpieczne do ponownego uruchomienia',
              ),
              onTap: () => _migrateAuthorizations(context),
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
                MaterialPageRoute(
                  builder: (_) => const RosterAutomationSettingsScreen(),
                ),
              ),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.schedule_outlined),
              title: const Text('Godziny pracy drużyn'),
              subtitle: const Text(
                'Godziny zmian I/II/III dla drużyn 1-36 — steruje oknem '
                'czasowym banera zmiany i przypomnieniami przed służbą',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const AdminTeamShiftHoursScreen(),
                ),
              ),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.monitor_heart_outlined),
              title: const Text('Monitoring auto-wykrywania odjazdu'),
              subtitle: const Text(
                'Historia auto-wykryć i podgląd czujnika na żywo (eksperymentalne)',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const AdminMotionMonitoringScreen(),
                ),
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
                MaterialPageRoute(
                  builder: (_) => const AdminSzlakTravelTimesScreen(),
                ),
              ),
            ),
          ),
          if (!kIsWeb)
            Card(
              child: ListTile(
                leading: const Icon(Icons.bluetooth_searching),
                title: const Text('Beacony BLE stacji'),
                subtitle: const Text(
                  'Rejestracja nadajników po stacjach/torach (eksperymentalne, tylko natywnie)',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const AdminBeaconRegistrationScreen(),
                  ),
                ),
              ),
            ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.route),
              title: const Text('Profile wzorcowe odcinków'),
              subtitle: const Text(
                'Przegląd/edycja/kasowanie nagranych profili dla 3. metody auto-wykrywania (eksperymentalne)',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const AdminReferenceProfilesScreen(),
                ),
              ),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.my_location),
              title: const Text('Test pozycjonowania (dead reckoning)'),
              subtitle: const Text(
                'Zgrubny test, czy samo całkowanie akcelerometru trafia mniej więcej na mapie (eksperymentalne)',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const MetroGeometryMapScreen(),
                ),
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
  State<_AuthorizationWarningDaysDialog> createState() =>
      _AuthorizationWarningDaysDialogState();
}

class _AuthorizationWarningDaysDialogState
    extends State<_AuthorizationWarningDaysDialog> {
  late int _selected = widget.initial;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Powiadomienia o kończącej się autoryzacji'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Ile dni przed wygaśnięciem ostrzegać maszynistę (baner na ekranie głównym i powiadomienie)?',
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: AppSettingsService.authorizationWarningDayOptions.map((
              d,
            ) {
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
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Anuluj'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _selected),
          child: const Text('Zapisz'),
        ),
      ],
    );
  }
}
