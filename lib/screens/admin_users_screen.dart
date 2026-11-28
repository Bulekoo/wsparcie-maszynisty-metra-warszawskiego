import 'package:flutter/material.dart';

import '../models/staff_position.dart';
import '../services/admin_service.dart';
import '../services/auth_service.dart';
import 'admin_user_edit_screen.dart';

/// Konta widoczne na liście po wyszukiwaniu i filtrach, oczekujące na
/// zatwierdzenie na górze.
///
/// [position] zawęża mocniej niż [group] (stanowisko należy do jednej
/// grupy), więc gdy jest podane, [group] nie ma już znaczenia. [adminsOnly]
/// działa niezależnie od stanowiska — administrator aplikacji to flaga, a
/// nie stanowisko, więc bywa nim ktoś z dowolnej grupy.
///
/// Kolejność wejściowa (alfabetyczna z AdminService.listUsers) zostaje w
/// obrębie „oczekujących” i „zatwierdzonych”: dzielimy listę na dwie zamiast
/// sortować, bo List.sort w Darcie nie jest stabilny i przy dłuższej liście
/// mieszał nazwiska.
List<AppUser> filterAccounts(
  List<AppUser> users, {
  String query = '',
  StaffGroup? group,
  StaffPosition? position,
  bool adminsOnly = false,
}) {
  final q = query.trim().toLowerCase();
  final matching = users.where((u) {
    if (adminsOnly && !u.isAdmin) return false;
    if (position != null) {
      if (u.position != position) return false;
    } else if (group != null && u.position.group != group) {
      return false;
    }
    if (q.isEmpty) return true;
    return u.displayName.toLowerCase().contains(q) ||
        u.email.toLowerCase().contains(q);
  }).toList();
  return [
    ...matching.where((u) => !u.approved),
    ...matching.where((u) => u.approved),
  ];
}

class AdminUsersScreen extends StatefulWidget {
  const AdminUsersScreen({super.key});

  @override
  State<AdminUsersScreen> createState() => _AdminUsersScreenState();
}

class _AdminUsersScreenState extends State<AdminUsersScreen> {
  final _adminService = AdminService();
  late Future<List<AppUser>> _usersFuture;
  String _query = '';
  StaffGroup? _group;
  StaffPosition? _position;
  bool _adminsOnly = false;

  @override
  void initState() {
    super.initState();
    _usersFuture = _adminService.listUsers();
  }

  void _reload() {
    setState(() => _usersFuture = _adminService.listUsers());
  }

  Future<void> _approve(AppUser user) async {
    await _adminService.approveUser(user.uid);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Zatwierdzono konto ${user.hasProfileData ? user.displayName : user.email}')),
      );
      _reload();
    }
  }

  Widget _chipRow(List<Widget> chips) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          for (final chip in chips)
            Padding(padding: const EdgeInsets.only(right: 8), child: chip),
        ],
      ),
    );
  }

  Widget _buildFilters() {
    final group = _group;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _chipRow([
          ChoiceChip(
            label: const Text('Wszyscy'),
            selected: group == null,
            onSelected: (_) => setState(() {
              _group = null;
              _position = null;
            }),
          ),
          for (final g in StaffGroup.values)
            ChoiceChip(
              label: Text(g.label),
              selected: group == g,
              // Stanowisko należy do jednej grupy — po zmianie grupy stary
              // wybór stanowiska nie pasowałby do niczego.
              onSelected: (_) => setState(() {
                _group = g;
                _position = null;
              }),
            ),
          FilterChip(
            avatar: const Icon(Icons.admin_panel_settings, size: 18),
            label: const Text('Administratorzy'),
            selected: _adminsOnly,
            onSelected: (v) => setState(() => _adminsOnly = v),
          ),
        ]),
        if (group != null) ...[
          const SizedBox(height: 4),
          _chipRow([
            ChoiceChip(
              label: const Text('Wszystkie stanowiska'),
              selected: _position == null,
              onSelected: (_) => setState(() => _position = null),
            ),
            for (final p in StaffPosition.values.where((p) => p.group == group))
              ChoiceChip(
                label: Text(p.label),
                selected: _position == p,
                onSelected: (_) => setState(() => _position = p),
              ),
          ]),
        ],
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _buildSubtitle(AppUser u) {
    final parts = [
      if (u.hasProfileData) u.email,
      u.position.label,
      if (!u.approved) 'oczekuje na zatwierdzenie',
    ];
    final line = Text(parts.join(' · '));
    if (!u.isAdmin) return line;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        line,
        const SizedBox(height: 4),
        // Osobny wyróżnik, a nie kolejne słowo w wierszu: administrator to
        // nie stanowisko, tylko flaga obok niego — i warto od razu widzieć,
        // które konta ją mają.
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: scheme.primaryContainer,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            'administrator',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: scheme.onPrimaryContainer,
            ),
          ),
        ),
      ],
    );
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
          _buildFilters(),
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
                final filtered = filterAccounts(
                  snapshot.data ?? [],
                  query: _query,
                  group: _group,
                  position: _position,
                  adminsOnly: _adminsOnly,
                );
                if (filtered.isEmpty) {
                  return const Center(child: Text('Brak kont pasujących do wyszukiwania i filtrów'));
                }
                return ListView.builder(
                  itemCount: filtered.length,
                  itemBuilder: (context, index) {
                    final u = filtered[index];
                    final pending = !u.approved;
                    return ListTile(
                      leading: CircleAvatar(
                        backgroundColor: pending ? Colors.amber.withValues(alpha: 0.3) : null,
                        child: Icon(pending ? Icons.hourglass_top : Icons.person),
                      ),
                      title: Text(u.hasProfileData ? u.displayName : u.email),
                      subtitle: _buildSubtitle(u),
                      trailing: pending
                          ? TextButton(
                              onPressed: () => _approve(u),
                              child: const Text('Zatwierdź'),
                            )
                          : const Icon(Icons.chevron_right),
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
