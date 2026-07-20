import 'package:flutter/material.dart';

import '../models/user_role.dart';
import '../services/admin_service.dart';
import '../services/auth_service.dart';
import 'admin_user_edit_screen.dart';

class AdminUsersScreen extends StatefulWidget {
  const AdminUsersScreen({super.key});

  @override
  State<AdminUsersScreen> createState() => _AdminUsersScreenState();
}

class _AdminUsersScreenState extends State<AdminUsersScreen> {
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
      appBar: AppBar(title: const Text('Konta użytkowników')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              decoration: const InputDecoration(
                labelText: 'Szukaj (nazwisko, imię, e-mail)',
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
                final users = snapshot.data ?? [];
                final filtered = _query.isEmpty
                    ? users
                    : users.where((u) {
                        return u.displayName.toLowerCase().contains(_query) ||
                            u.email.toLowerCase().contains(_query);
                      }).toList();
                if (filtered.isEmpty) {
                  return const Center(child: Text('Brak kont pasujących do wyszukiwania'));
                }
                return ListView.builder(
                  itemCount: filtered.length,
                  itemBuilder: (context, index) {
                    final u = filtered[index];
                    return ListTile(
                      leading: const CircleAvatar(child: Icon(Icons.person)),
                      title: Text(u.hasProfileData ? u.displayName : u.email),
                      subtitle: Text(u.hasProfileData ? '${u.email} · ${u.role.label}' : u.role.label),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () async {
                        final changed = await Navigator.push<bool>(
                          context,
                          MaterialPageRoute(builder: (_) => AdminUserEditScreen(user: u)),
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
