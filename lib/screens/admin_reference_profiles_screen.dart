import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/line_reference_profile.dart';
import '../providers/auth_provider.dart';
import '../services/line_reference_profile_sync_service.dart';
import '../utils/station_direction.dart';

/// Przegląd/edycja/kasowanie opublikowanych profili wzorcowych (patrz
/// LineReferenceProfile, ReferenceProfilePromotionScreen) — bez tego jedyny
/// sposób na poprawienie błędnego profilu byłby ponowny, cały fizyczny
/// przejazd referencyjny. Edycja pozwala poprawić parametry ręcznie (np. gdy
/// algorytm ekstrakcji źle wyznaczył strefę hamowania), bez nagrywania od
/// nowa.
class AdminReferenceProfilesScreen extends StatefulWidget {
  const AdminReferenceProfilesScreen({super.key});

  @override
  State<AdminReferenceProfilesScreen> createState() => _AdminReferenceProfilesScreenState();
}

class _AdminReferenceProfilesScreenState extends State<AdminReferenceProfilesScreen> {
  final _sync = LineReferenceProfileSyncService();

  // Utworzony RAZ, nie przy każdym build() — patrz identyczny komentarz w
  // AdminBeaconRegistrationScreen: gdyby watchAll() było wołane wprost w
  // StreamBuilder.stream, każdy setState (np. po edycji) zaczynałby
  // nasłuchiwanie Firestore od zera.
  late final Stream<List<LineReferenceProfile>> _profilesStream = _sync.watchAll();

  Future<void> _confirmDelete(LineReferenceProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Usunąć profil wzorcowy?'),
        content: Text(
          '${profile.line} • ${profile.fromStationCode} → ${profile.toStationCode}\n\n'
          'Ta metoda auto-wykrywania na tym odcinku spadnie z powrotem do zwykłego '
          'szlaku administratora, dopóki ktoś nie opublikuje nowego profilu.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Anuluj')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Usuń')),
        ],
      ),
    );
    if (confirmed != true) return;
    await _sync.delete(profile.docId);
  }

  Future<void> _edit(LineReferenceProfile profile) async {
    final result = await showDialog<({int legDurationSeconds, int brakingZoneOnsetSeconds})>(
      context: context,
      builder: (_) => _EditProfileDialog(profile: profile),
    );
    if (result == null || !mounted) return;
    final appUser = context.read<AuthProvider>().appUser;
    await _sync.upsert(
      LineReferenceProfile(
        line: profile.line,
        fromStationCode: profile.fromStationCode,
        toStationCode: profile.toStationCode,
        legDurationSeconds: result.legDurationSeconds,
        brakingZoneOnsetSeconds: result.brakingZoneOnsetSeconds,
        recordedAt: DateTime.now(),
        recordedByUid: appUser?.uid ?? profile.recordedByUid,
        recordedByName: '${appUser?.displayName ?? profile.recordedByName} (edycja ręczna)',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Profile wzorcowe odcinków')),
      body: StreamBuilder<List<LineReferenceProfile>>(
        stream: _profilesStream,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text('Błąd wczytywania: ${snapshot.error}', style: const TextStyle(color: Colors.red)),
              ),
            );
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final profiles = [...snapshot.data!]
            ..sort((a, b) {
              final lineCompare = a.line.compareTo(b.line);
              if (lineCompare != 0) return lineCompare;
              return stationCodeNumber(a.fromStationCode).compareTo(stationCodeNumber(b.fromStationCode));
            });
          if (profiles.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Brak opublikowanych profili wzorcowych — admin może je nagrać z raportu '
                  'zakończonej służby ("Zapisz jako profil wzorcowy").',
                  textAlign: TextAlign.center,
                ),
              ),
            );
          }
          return ListView.builder(
            padding: const EdgeInsets.all(12),
            itemCount: profiles.length,
            itemBuilder: (context, index) {
              final p = profiles[index];
              return Card(
                child: ListTile(
                  title: Text('${p.line} • ${p.fromStationCode} → ${p.toStationCode}'),
                  subtitle: Text(
                    'Czas przejazdu: ${p.legDurationSeconds}s • Strefa hamowania: ostatnie '
                    '${p.legDurationSeconds - p.brakingZoneOnsetSeconds}s\n'
                    'Nagrał: ${p.recordedByName}',
                  ),
                  isThreeLine: true,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(icon: const Icon(Icons.edit_outlined), onPressed: () => _edit(p)),
                      IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => _confirmDelete(p)),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _EditProfileDialog extends StatefulWidget {
  final LineReferenceProfile profile;

  const _EditProfileDialog({required this.profile});

  @override
  State<_EditProfileDialog> createState() => _EditProfileDialogState();
}

class _EditProfileDialogState extends State<_EditProfileDialog> {
  late final _legDurationController = TextEditingController(text: widget.profile.legDurationSeconds.toString());
  late final _brakingZoneController = TextEditingController(text: widget.profile.brakingZoneOnsetSeconds.toString());
  String? _error;

  @override
  void dispose() {
    _legDurationController.dispose();
    _brakingZoneController.dispose();
    super.dispose();
  }

  void _save() {
    final legDuration = int.tryParse(_legDurationController.text);
    final brakingZone = int.tryParse(_brakingZoneController.text);
    if (legDuration == null || legDuration <= 0) {
      setState(() => _error = 'Czas przejazdu musi być dodatnią liczbą sekund');
      return;
    }
    if (brakingZone == null || brakingZone < 0 || brakingZone > legDuration) {
      setState(() => _error = 'Strefa hamowania musi być liczbą sekund między 0 a czasem przejazdu');
      return;
    }
    Navigator.pop(context, (legDurationSeconds: legDuration, brakingZoneOnsetSeconds: brakingZone));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('${widget.profile.fromStationCode} → ${widget.profile.toStationCode}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _legDurationController,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Czas przejazdu (sekundy)'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _brakingZoneController,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Początek strefy hamowania (sekundy od odjazdu)',
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: const TextStyle(color: Colors.red, fontSize: 12)),
          ],
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Anuluj')),
        FilledButton(onPressed: _save, child: const Text('Zapisz')),
      ],
    );
  }
}
