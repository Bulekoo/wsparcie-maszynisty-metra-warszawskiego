import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/roster_entry.dart';
import '../providers/auth_provider.dart';
import '../providers/roster_provider.dart';
import 'monthly_schedule_screen.dart';
import 'roster_upload_screen.dart';
import 'roster_viewer_screen.dart';

class RosterScreen extends StatefulWidget {
  const RosterScreen({super.key});

  @override
  State<RosterScreen> createState() => _RosterScreenState();
}

class _RosterScreenState extends State<RosterScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final provider = context.read<RosterProvider>();
      if (provider.rosters.isEmpty) provider.loadRosters();
    });
  }

  Future<void> _confirmDelete(RosterEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Usunąć grafik?'),
        content: Text('Grafik "${entry.label}" zostanie trwale usunięty.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Anuluj')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Usuń')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final deleted = await context.read<RosterProvider>().deleteRoster(entry);
    if (deleted || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Nie udało się usunąć grafiku — sprawdź połączenie i spróbuj ponownie')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<RosterProvider>();
    final auth = context.watch<AuthProvider>();
    // Pliki grafików (wgrywanie/usuwanie zdjęć) to utrzymanie aplikacji —
    // techniczna flaga administratora, nie uprawnienie ze stanowiska.
    final isAdmin = auth.appUser?.isAdmin ?? false;

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Grafiki'),
          actions: [
            if (isAdmin)
              IconButton(
                icon: const Icon(Icons.add_photo_alternate),
                tooltip: 'Dodaj grafik (administrator)',
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const RosterUploadScreen()),
                ),
              ),
          ],
          bottom: const TabBar(
            tabs: [Tab(text: 'Zdjęcia'), Tab(text: 'Tabela (test)')],
          ),
        ),
        body: TabBarView(
          children: [
            _buildPhotosTab(provider, isAdmin),
            const MonthlyScheduleScreen(),
          ],
        ),
      ),
    );
  }

  Widget _buildPhotosTab(RosterProvider provider, bool isAdmin) {
    if (provider.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    // Błąd zastępuje listę tylko wtedy, gdy nie ma czego pokazać — po
    // nieudanym usunięciu/uploadzie wczytane wcześniej grafiki są nadal
    // poprawne i mają zostać widoczne, a błąd idzie jako pasek nad listą.
    if (provider.rosters.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                provider.errorMessage ??
                    (isAdmin
                        ? 'Brak grafików — dodaj pierwszy przyciskiem u góry'
                        : 'Grafiki nie zostały jeszcze dodane'),
                textAlign: TextAlign.center,
              ),
              if (provider.errorMessage != null) ...[
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: provider.loadRosters,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Spróbuj ponownie'),
                ),
              ],
            ],
          ),
        ),
      );
    }
    return Column(
      children: [
        if (provider.errorMessage != null)
          MaterialBanner(
            content: Text(provider.errorMessage!),
            leading: const Icon(Icons.error_outline),
            actions: [
              TextButton(onPressed: provider.loadRosters, child: const Text('Odśwież')),
            ],
          ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: provider.loadRosters,
            child: ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: provider.rosters.length,
              itemBuilder: (context, index) {
                final entry = provider.rosters[index];
                return _RosterTile(
                  entry: entry,
                  isAdmin: isAdmin,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => RosterViewerScreen(entry: entry)),
                  ),
                  onDelete: () => _confirmDelete(entry),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

const _lineColors = {'M1': Color(0xFF00A651), 'M2': Color(0xFFD6001E)};

class _RosterTile extends StatelessWidget {
  final RosterEntry entry;
  final bool isAdmin;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  const _RosterTile({
    required this.entry,
    required this.isAdmin,
    required this.onTap,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final firstPage = entry.pages.isNotEmpty ? entry.pages.first : null;
    final lineColor = _lineColors[entry.line];
    final subtitleParts = [
      if (entry.line.isNotEmpty) entry.line,
      if (entry.pages.length > 1) '${entry.pages.length} stron',
      'Dodano: ${DateFormat('dd.MM.yyyy HH:mm').format(entry.uploadedAt)}',
    ];

    return Card(
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: firstPage != null && firstPage.isImage
              ? Image.network(
                  firstPage.downloadUrl,
                  width: 48,
                  height: 48,
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) =>
                      const Icon(Icons.broken_image, size: 32),
                )
              : const SizedBox(
                  width: 48,
                  height: 48,
                  child: Icon(Icons.description, size: 32),
                ),
        ),
        title: Row(
          children: [
            if (lineColor != null) ...[
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(color: lineColor, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
            ],
            Expanded(child: Text(entry.label, overflow: TextOverflow.ellipsis)),
          ],
        ),
        subtitle: Text(subtitleParts.join(' · ')),
        trailing: isAdmin
            ? IconButton(
                icon: const Icon(Icons.delete_outline),
                tooltip: 'Usuń',
                onPressed: onDelete,
              )
            : const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }
}
