import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../providers/shift_provider.dart';
import '../services/sensor_recorder_service.dart';

/// Włączanie rejestratora czujników i zarządzanie nagraniami (udostępnij do
/// analizy / usuń). Samo nagrywanie startuje i kończy się razem ze służbą —
/// w trakcie jazdy nic tu nie trzeba klikać.
class SensorRecorderScreen extends StatefulWidget {
  const SensorRecorderScreen({super.key});

  @override
  State<SensorRecorderScreen> createState() => _SensorRecorderScreenState();
}

class _SensorRecorderScreenState extends State<SensorRecorderScreen> {
  final _recorder = SensorRecorderService.instance;
  bool? _enabled;
  List<SensorRecordingInfo> _recordings = const [];
  bool _busy = false;
  Timer? _refresh;

  static final _dateFormat = DateFormat('dd.MM.yyyy HH:mm');

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    // Rozmiar bieżącego nagrania rośnie — odświeżamy listę co kilka sekund.
    _refresh = Timer.periodic(const Duration(seconds: 5), (_) => unawaited(_loadRecordings()));
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final enabled = await SensorRecorderService.isEnabled();
    if (!mounted) return;
    setState(() => _enabled = enabled);
    await _loadRecordings();
  }

  Future<void> _loadRecordings() async {
    final list = await _recorder.listRecordings();
    if (!mounted) return;
    setState(() => _recordings = list);
  }

  Future<void> _setEnabled(bool value) async {
    setState(() => _enabled = value);
    await SensorRecorderService.setEnabled(value);
    if (!mounted) return;
    final shifts = context.read<ShiftProvider>();
    if (value) {
      await shifts.startSensorRecordingIfEnabled();
    } else {
      await _recorder.stop();
    }
    await _loadRecordings();
  }

  Future<void> _share(SensorRecordingInfo recording) async {
    setState(() => _busy = true);
    try {
      final zip = await _recorder.exportZip(recording);
      await Share.shareXFiles(
        [XFile(zip.path, mimeType: 'application/zip')],
        subject: 'Nagranie czujników ${recording.id}',
        text: 'Nagranie czujników z aplikacji Wsparcie maszynisty (${recording.id}).',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Nie udało się przygotować pliku: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(SensorRecordingInfo recording) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Usunąć nagranie?'),
        content: Text(recording.id),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Anuluj')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Usuń')),
        ],
      ),
    );
    if (ok != true) return;
    await _recorder.delete(recording);
    await _loadRecordings();
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final hasShift = context.watch<ShiftProvider>().activeShift != null;
    return Scaffold(
      appBar: AppBar(title: const Text('Rejestrator czujników')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Nagrywa wszystkie czujniki telefonu przez całą służbę — ruch, obrót, '
            'pole magnetyczne, ciśnienie, światło, zbliżeniowy, poziom dźwięku '
            '(bez nagrywania rozmów, tylko głośność) i nadajniki Bluetooth w '
            'pobliżu — razem z momentami potwierdzenia odjazdu. Służy do '
            'zaprojektowania pewniejszego wykrywania odjazdu ze stacji.',
          ),
          const SizedBox(height: 8),
          const Text(
            'Nagrywanie zaczyna się samo przy rozpoczęciu służby i kończy przy jej '
            'zakończeniu. W trakcie jazdy nic nie trzeba robić — telefon najlepiej '
            'zamocować w kabinie zawsze w tym samym miejscu, z włączonym ekranem '
            'zegara punktualności.',
            style: TextStyle(fontStyle: FontStyle.italic),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Nagrywaj czujniki podczas służby'),
            subtitle: Text(
              hasShift
                  ? 'Służba trwa — po włączeniu nagrywanie rusza od razu.'
                  : 'Ruszy przy rozpoczęciu najbliższej służby.',
            ),
            value: _enabled ?? false,
            onChanged: _enabled == null ? null : _setEnabled,
          ),
          ValueListenableBuilder<SensorRecorderStatus?>(
            valueListenable: _recorder.status,
            builder: (context, status, _) {
              if (status == null) return const SizedBox.shrink();
              final minutes = DateTime.now().difference(status.startedAt).inMinutes;
              return Card(
                color: Colors.red.withValues(alpha: 0.08),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.fiber_manual_record, color: Colors.red, size: 16),
                          const SizedBox(width: 6),
                          Text('Nagrywa od $minutes min', style: const TextStyle(fontWeight: FontWeight.bold)),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text('${NumberFormat.decimalPattern('pl').format(status.lines)} odczytów'),
                      for (final s in status.activeSources) Text('✓ $s'),
                      for (final p in status.problems)
                        Text('⚠ $p', style: const TextStyle(color: Colors.orange)),
                    ],
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 16),
          Text('Nagrania', style: Theme.of(context).textTheme.titleMedium),
          if (_recordings.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('Brak nagrań.'),
            ),
          for (final r in _recordings)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                r.id == _recorder.currentRecordingId ? Icons.fiber_manual_record : Icons.sensors,
                color: r.id == _recorder.currentRecordingId ? Colors.red : null,
              ),
              title: Text(r.startedAt != null ? _dateFormat.format(r.startedAt!) : r.id),
              subtitle: Text(
                [
                  if ((r.meta['meta'] as Map?)?['trainNumber'] != null)
                    'poc. ${(r.meta['meta'] as Map)['trainNumber']}',
                  _formatBytes(r.sizeBytes),
                  if (r.id == _recorder.currentRecordingId) 'w trakcie',
                ].join(' · '),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Udostępnij',
                    icon: const Icon(Icons.share),
                    onPressed: _busy || r.id == _recorder.currentRecordingId ? null : () => _share(r),
                  ),
                  IconButton(
                    tooltip: 'Usuń',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: r.id == _recorder.currentRecordingId ? null : () => _delete(r),
                  ),
                ],
              ),
            ),
          if (_busy) const LinearProgressIndicator(),
        ],
      ),
    );
  }
}
