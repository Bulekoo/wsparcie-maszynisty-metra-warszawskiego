import 'package:flutter/material.dart';

import '../data/repositories/shift_repository.dart';
import '../services/admin_service.dart';
import '../services/auth_service.dart';
import 'authorization_edit_screen.dart';

/// Lista kont (z wyszukiwarką) do zarządzania autoryzacjami — dostępna dla
/// instruktora i administratora, w przeciwieństwie do pełnego panelu
/// administratora (patrz home_screen.dart). Osoby aktywne teraz na służbie
/// pokazują się na górze listy — to zwykle właśnie one interesują
/// instruktora najbardziej.
class AuthorizationsScreen extends StatefulWidget {
  const AuthorizationsScreen({super.key});

  @override
  State<AuthorizationsScreen> createState() => _AuthorizationsScreenState();
}

class _AuthData {
  final List<AppUser> users;
  final Set<String> activeUids;
  _AuthData({required this.users, required this.activeUids});
}

class _AuthorizationsScreenState extends State<AuthorizationsScreen> {
  final _adminService = AdminService();
  final _shiftRepository = ShiftRepository();
  late Future<_AuthData> _dataFuture;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _dataFuture = _load();
  }

  Future<_AuthData> _load() async {
    final usersFuture = _adminService.listUsers();
    final activeShiftsFuture = _shiftRepository.getAllActiveShifts();
    final users = await usersFuture;
    final activeShifts = await activeShiftsFuture;
    return _AuthData(users: users, activeUids: activeShifts.map((s) => s.uid).toSet());
  }

  void _reload() {
    setState(() => _dataFuture = _load());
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
            child: FutureBuilder<_AuthData>(
              future: _dataFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return const Center(child: Text('Nie udało się pobrać listy kont'));
                }
                final data = snapshot.data!;
                final users = data.users.where((u) => u.exists).toList();
                final filtered = _query.isEmpty
                    ? users
                    : users.where((u) {
                        return u.displayName.toLowerCase().contains(_query) ||
                            u.serviceNumber.contains(_query);
                      }).toList();
                if (filtered.isEmpty) {
                  return const Center(child: Text('Brak kont pasujących do wyszukiwania'));
                }
                final active = filtered.where((u) => data.activeUids.contains(u.uid)).toList();
                final rest = filtered.where((u) => !data.activeUids.contains(u.uid)).toList();
                final ordered = [...active, ...rest];
                return ListView.builder(
                  itemCount: ordered.length,
                  itemBuilder: (context, index) {
                    final u = ordered[index];
                    final isActive = data.activeUids.contains(u.uid);
                    return ListTile(
                      leading: CircleAvatar(
                        backgroundColor: isActive ? Colors.green.withValues(alpha: 0.2) : null,
                        child: Icon(
                          isActive ? Icons.directions_railway : Icons.badge_outlined,
                          color: isActive ? Colors.green : null,
                        ),
                      ),
                      title: Text(u.hasProfileData ? u.displayName : u.email),
                      subtitle: Text(
                        u.authorizations.isEmpty
                            ? 'Brak autoryzacji'
                            : u.authorizations.map((a) => a.type.label).join(', '),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isActive)
                            const Padding(
                              padding: EdgeInsets.only(right: 4),
                              child: Chip(
                                label: Text('Na służbie', style: TextStyle(fontSize: 10)),
                                backgroundColor: Colors.greenAccent,
                                visualDensity: VisualDensity.compact,
                                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                            ),
                          const Icon(Icons.chevron_right),
                        ],
                      ),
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
