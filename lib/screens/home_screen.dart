import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/user_role.dart';
import '../providers/auth_provider.dart';
import 'admin_panel_screen.dart';
import 'checklist_screen.dart';
import 'directory_screen.dart';
import 'incident_form_screen.dart';
import 'incident_list_screen.dart';
import 'instructor_reports_screen.dart';
import 'profile_screen.dart';
import 'punctuality_clock_screen.dart';
import 'roster_screen.dart';
import 'schedules_screen.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final appUser = auth.appUser;
    final canSeeReports = appUser != null &&
        (appUser.role == UserRole.instruktor || appUser.role == UserRole.administrator);
    final isAdmin = appUser?.role == UserRole.administrator;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Maszynista Metra'),
        bottom: appUser == null
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(20),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: GestureDetector(
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const ProfileScreen()),
                    ),
                    child: Text(
                      '${appUser.displayName} · ${appUser.role.label}',
                      style: const TextStyle(fontSize: 12, decoration: TextDecoration.underline),
                    ),
                  ),
                ),
              ),
        actions: [
          IconButton(
            icon: const Icon(Icons.person),
            tooltip: 'Mój profil',
            onPressed: appUser == null
                ? null
                : () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const ProfileScreen()),
                    ),
          ),
          IconButton(
            icon: const Icon(Icons.logout),
            tooltip: 'Wyloguj',
            onPressed: () => auth.signOut(),
          ),
        ],
      ),
      body: GridView.count(
        padding: const EdgeInsets.all(16),
        crossAxisCount: 2,
        mainAxisSpacing: 16,
        crossAxisSpacing: 16,
        children: [
          _HomeTile(
            icon: Icons.access_time_filled,
            label: 'Zegar punktualności',
            color: Colors.blueAccent,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const PunctualityClockScreen()),
            ),
          ),
          _HomeTile(
            icon: Icons.map,
            label: 'Rozkłady i trasy',
            color: Colors.teal,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const SchedulesScreen()),
            ),
          ),
          _HomeTile(
            icon: Icons.report_problem,
            label: 'Zgłoś usterkę',
            color: Colors.orangeAccent,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const IncidentFormScreen()),
            ),
          ),
          _HomeTile(
            icon: Icons.checklist,
            label: 'Checklisty',
            color: Colors.purpleAccent,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ChecklistScreen()),
            ),
          ),
          _HomeTile(
            icon: Icons.contact_phone,
            label: 'Spis telefonów',
            color: Colors.lightGreen,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const DirectoryScreen()),
            ),
          ),
          _HomeTile(
            icon: Icons.event_note,
            label: 'Grafiki',
            color: Colors.indigoAccent,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const RosterScreen()),
            ),
          ),
          if (canSeeReports)
            _HomeTile(
              icon: Icons.assignment_ind,
              label: 'Zgłoszenia maszynistów',
              color: Colors.redAccent,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const InstructorReportsScreen()),
              ),
            ),
          if (isAdmin)
            _HomeTile(
              icon: Icons.admin_panel_settings,
              label: 'Panel administratora',
              color: Colors.amber,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const AdminPanelScreen()),
              ),
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const IncidentListScreen()),
        ),
        icon: const Icon(Icons.list_alt),
        label: const Text('Historia zgłoszeń'),
      ),
    );
  }
}

class _HomeTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _HomeTile({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      color: color.withValues(alpha: 0.15),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: color.withValues(alpha: 0.4)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 48, color: color),
            const SizedBox(height: 12),
            Text(
              label,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }
}
