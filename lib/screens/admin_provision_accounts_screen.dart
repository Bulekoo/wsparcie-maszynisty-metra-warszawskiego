import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/contact.dart';
import '../providers/directory_provider.dart';
import '../services/account_provisioning_service.dart';
import '../services/admin_service.dart';

/// Zakładanie kont użytkowników na podstawie spisu telefonów: administrator
/// widzi listę kontaktów i dla tych bez konta może jednym przyciskiem
/// założyć login (numer służbowy) + hasło tymczasowe do przekazania
/// kierowcy. Samo hasło pokazujemy tylko raz, zaraz po utworzeniu — Firebase
/// nie pozwala go odczytać ponownie później.
class AdminProvisionAccountsScreen extends StatefulWidget {
  const AdminProvisionAccountsScreen({super.key});

  @override
  State<AdminProvisionAccountsScreen> createState() =>
      _AdminProvisionAccountsScreenState();
}

class _AdminProvisionAccountsScreenState
    extends State<AdminProvisionAccountsScreen> {
  final _adminService = AdminService();
  final _provisioningService = AccountProvisioningService();

  bool _isLoading = true;
  String? _errorMessage;
  Set<String> _existingServiceNumbers = {};
  String? _busyEvidenceNumber;
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      final directory = context.read<DirectoryProvider>();
      if (directory.contacts.isEmpty) await directory.loadContacts();
      final users = await _adminService.listUsers();
      _existingServiceNumbers = users
          .map((u) => u.serviceNumber.trim())
          .where((s) => s.isNotEmpty)
          .toSet();
    } catch (e) {
      _errorMessage = 'Nie udało się wczytać danych';
    }
    if (mounted) setState(() => _isLoading = false);
  }

  Future<void> _createAccount(Contact contact) async {
    setState(() => _busyEvidenceNumber = contact.evidenceNumber);
    try {
      final account = await _provisioningService.createAccountForContact(
        contact,
      );
      _existingServiceNumbers = {
        ..._existingServiceNumbers,
        contact.evidenceNumber,
      };
      if (mounted) await _showCredentialsDialog(contact, account);
    } catch (e) {
      final String message;
      if (e is OrphanedAuthAccountException) {
        message =
            'Konto logowania ${contact.evidenceNumber} powstało, ale zapis profilu się nie '
            'udał i nie dało się go cofnąć — usuń tego użytkownika w konsoli Firebase '
            '(Authentication) i spróbuj ponownie.';
      } else if (e.toString().contains('email-already-in-use')) {
        // Numer bez dokumentu `users` na liście = konto logowania w Firebase
        // Auth bez profilu (np. po „Usuń konto”, które z aplikacji nie może
        // skasować konta Auth) — nie da się go odtworzyć stąd, a sam
        // komunikat „już istnieje” odsyłał administratora w ślepy zaułek.
        message = _existingServiceNumbers.contains(contact.evidenceNumber.trim())
            ? 'Konto dla tego numeru służbowego już istnieje'
            : 'Konto logowania ${contact.evidenceNumber} istnieje w Firebase Auth, ale bez '
                'profilu w aplikacji (np. po wcześniejszym usunięciu konta). Usuń tego '
                'użytkownika w konsoli Firebase (Authentication) i załóż konto ponownie.';
      } else {
        message = 'Nie udało się założyć konta';
      }
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _busyEvidenceNumber = null);
    }
  }

  Future<void> _showCredentialsDialog(
    Contact contact,
    ProvisionedAccount account,
  ) {
    return showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Konto utworzone'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(contact.fullName),
            const SizedBox(height: 16),
            const Text(
              'Login (numer służbowy):',
              style: TextStyle(color: Colors.grey),
            ),
            SelectableText(
              account.serviceNumber,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            const Text(
              'Hasło tymczasowe:',
              style: TextStyle(color: Colors.grey),
            ),
            SelectableText(
              account.tempPassword,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                fontFamily: 'monospace',
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Zapisz albo zrób zrzut ekranu — to hasło nie będzie już nigdzie widoczne. '
              'Przekaż je kierowcy; przy pierwszym logowaniu aplikacja wymusi ustawienie '
              'własnego hasła.',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Zamknąłem/zapisałem'),
          ),
        ],
      ),
    );
  }

  List<Contact> _filteredContacts(List<Contact> contacts) {
    if (_query.isEmpty) return contacts;
    return contacts.where((c) {
      return c.fullName.toLowerCase().contains(_query) ||
          c.evidenceNumber.toLowerCase().contains(_query) ||
          (c.driverNumber?.toLowerCase().contains(_query) ?? false);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final directory = context.watch<DirectoryProvider>();
    final contacts = _filteredContacts(directory.contacts);

    return Scaffold(
      appBar: AppBar(title: const Text('Zakładanie kont z listy kontaktów')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              decoration: const InputDecoration(
                labelText: 'Szukaj (imię, nazwisko, numer służbowy)',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
            ),
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _errorMessage != null
                ? Center(child: Text(_errorMessage!))
                : contacts.isEmpty
                ? const Center(
                    child: Text('Brak kontaktów pasujących do wyszukiwania'),
                  )
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView.builder(
                      padding: const EdgeInsets.all(12),
                      itemCount: contacts.length,
                      itemBuilder: (context, index) {
                        final contact = contacts[index];
                        final hasAccount = _existingServiceNumbers.contains(
                          contact.evidenceNumber.trim(),
                        );
                        final missingEvidenceNumber = contact.evidenceNumber
                            .trim()
                            .isEmpty;
                        final isBusy =
                            _busyEvidenceNumber == contact.evidenceNumber;

                        return Card(
                          child: ListTile(
                            title: Text(contact.fullName),
                            subtitle: Text(
                              missingEvidenceNumber
                                  ? 'Brak numeru służbowego w spisie'
                                  : 'Nr ew. ${contact.evidenceNumber}',
                            ),
                            trailing: hasAccount
                                ? const Chip(
                                    avatar: Icon(
                                      Icons.check_circle,
                                      size: 18,
                                      color: Colors.green,
                                    ),
                                    label: Text('Konto aktywne'),
                                  )
                                : missingEvidenceNumber
                                ? null
                                : FilledButton(
                                    onPressed: isBusy
                                        ? null
                                        : () => _createAccount(contact),
                                    child: Text(
                                      isBusy ? 'Tworzenie...' : 'Utwórz konto',
                                    ),
                                  ),
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
