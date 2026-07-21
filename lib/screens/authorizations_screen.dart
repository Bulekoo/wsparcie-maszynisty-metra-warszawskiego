import 'package:flutter/material.dart';

import '../services/admin_service.dart';
import '../services/auth_service.dart';
import 'authorization_edit_screen.dart';

/// Lista kont (z wyszukiwarką) do zarządzania autoryzacjami — dostępna dla
/// instruktora i administratora, w przeciwieństwie do pełnego panelu
/// administratora (patrz home_screen.dart).
class AuthorizationsScreen extends StatefulWidget {
  const AuthorizationsScreen({super.key});

  @override
  State<AuthorizationsScreen> createState() => _AuthorizationsScreenState();
}

class _AuthorizationsScreenState extends State<AuthorizationsScreen> {
  final _adminService = AdminService();
  late Future<List<AppUser>> _usersFuture;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _usersFuture = _adminService.listUsers();
  }

  void _reload() {
    setState(() => _usersFuture = _adminService.listUsers());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Autoryzacje')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              decoration: const InputDecoration(
                labelText: 'Szukaj (nazwisko, imię, numer służbowy)',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
            ),
          ),
          Expanded(
            child: FutureBuilder<List<AppUser>>(
              future: _usersFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return const Center(child: Text('Nie udało się pobrać listy kont'));
                }
                final users = (snapshot.data ?? []).where((u) => u.exists).toList();
                final filtered = _query.isEmpty
                    ? users
                    : users.where((u) {
                        return u.displayName.toLowerCase().contains(_query) ||
                            u.serviceNumber.contains(_query);
                      }).toList();
                if (filtered.isEmpty) {
                  return const Center(child: Text('Brak kont pasujących do wyszukiwania'));
                }
                return ListView.builder(
                  itemCount: filtered.length,
                  itemBuilder: (context, index) {
                    final u = filtered[index];
                    return ListTile(
                      leading: const CircleAvatar(child: Icon(Icons.badge_outlined)),
                      title: Text(u.hasProfileData ? u.displayName : u.email),
                      subtitle: Text(
                        u.authorizations.isEmpty
                            ? 'Brak autoryzacji'
                            : u.authorizations.map((a) => a.type.label).join(', '),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () async {
                        final changed = await Navigator.push<bool>(
                          context,
                          MaterialPageRoute(builder: (_) => AuthorizationEditScreen(user: u)),
                        );
                        if (changed == true) _reload();
                      },
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
