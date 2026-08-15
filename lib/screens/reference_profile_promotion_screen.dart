import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repositories/departure_confirmation_repository.dart';
import '../data/repositories/schedule_repository.dart';
import '../data/repositories/shift_motion_sample_repository.dart';
import '../models/line_reference_profile.dart';
import '../models/shift.dart';
import '../providers/auth_provider.dart';
import '../services/line_reference_profile_sync_service.dart';
import '../utils/reference_profile_extraction.dart';

/// Promuje już nagrany, "czysty" przejazd (patrz reference_profile_extraction.dart)
/// na profil wzorcowy dla 3. metody auto-wykrywania — wyłącznie dla WŁASNEJ
/// służby administratora, bo źródłowe dane (potwierdzenia odjazdów, próbki
/// czujnika ruchu) są lokalne, zapisane tylko na telefonie, który je nagrał.
class ReferenceProfilePromotionScreen extends StatefulWidget {
  final Shift shift;

  const ReferenceProfilePromotionScreen({super.key, required this.shift});

  @override
  State<ReferenceProfilePromotionScreen> createState() => _ReferenceProfilePromotionScreenState();
}

class _ReferenceProfilePromotionScreenState extends State<ReferenceProfilePromotionScreen> {
  final _confirmationRepo = DepartureConfirmationRepository();
  final _sampleRepo = ShiftMotionSampleRepository();
  final _scheduleRepository = ScheduleRepository();
  final _referenceProfileSync = LineReferenceProfileSyncService();

  bool _loading = true;
  bool _hasSamples = true;
  List<CandidateLeg> _candidates = const [];
  final Set<int> _publishingIndices = {};
  final Set<int> _publishedIndices = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final samples = await _sampleRepo.getSamplesForShift(widget.shift.id);
    if (samples.isEmpty) {
      if (!mounted) return;
      setState(() {
        _hasSamples = false;
        _loading = false;
      });
      return;
    }
    final confirmations = await _confirmationRepo.getConfirmationsForShift(widget.shift.id);
    final stationNames = await _scheduleRepository.getStationNames(widget.shift.lineId);
    final candidates = await extractCandidateLegs(
      confirmations: confirmations,
      samples: samples,
      scheduleRepository: _scheduleRepository,
      stationName: (code) => stationNames[code] ?? code,
    );
    if (!mounted) return;
    setState(() {
      _candidates = candidates;
      _loading = false;
    });
  }

  Future<void> _publish(int index) async {
    final leg = _candidates[index];
    final appUser = context.read<AuthProvider>().appUser;
    if (appUser == null) return;
    setState(() => _publishingIndices.add(index));
    try {
      await _referenceProfileSync.upsert(
        LineReferenceProfile(
          line: widget.shift.lineName,
          fromStationCode: leg.fromStationCode,
          toStationCode: leg.toStationCode,
          legDurationSeconds: leg.legDurationSeconds,
          brakingZoneOnsetSeconds: leg.brakingZoneOnsetSeconds,
          recordedAt: DateTime.now(),
          recordedByUid: appUser.uid,
          recordedByName: appUser.displayName,
        ),
      );
      if (!mounted) return;
      setState(() {
        _publishingIndices.remove(index);
        _publishedIndices.add(index);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _publishingIndices.remove(index));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Nie udało się opublikować: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Zapisz jako profil wzorcowy')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : !_hasSamples
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Brak danych czujnika ruchu dla tej służby — sprawdź, czy zegar '
                      'punktualności był otwarty w trakcie jazdy i miał zgodę na dostęp do '
                      'akcelerometru.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : _candidates.isEmpty
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          'Brak czystych odcinków w tym przejeździe — każdy miał opóźnienie '
                          'lub wyprzedzenie większe niż 2 minuty na którymś końcu. Spróbuj '
                          'ponownie w spokojniejszych warunkach, najlepiej wieczorem.',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.all(16),
                      itemCount: _candidates.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final leg = _candidates[index];
                        final isPublishing = _publishingIndices.contains(index);
                        final isPublished = _publishedIndices.contains(index);
                        return Card(
                          child: ListTile(
                            title: Text('${leg.fromStationName} → ${leg.toStationName}'),
                            subtitle: Text(
                              'Czas przejazdu: ${leg.legDurationSeconds}s · '
                              'Strefa hamowania: ostatnie ${leg.legDurationSeconds - leg.brakingZoneOnsetSeconds}s',
                            ),
                            trailing: isPublished
                                ? const Icon(Icons.check_circle, color: Colors.green)
                                : isPublishing
                                    ? const SizedBox(
                                        width: 20,
                                        height: 20,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      )
                                    : OutlinedButton(
                                        onPressed: () => _publish(index),
                                        child: const Text('Publikuj'),
                                      ),
                          ),
                        );
                      },
                    ),
    );
  }
}
