import 'package:cloud_firestore/cloud_firestore.dart';

import '../data/repositories/shift_motion_sample_repository.dart';
import 'sync_outbox_service.dart';

/// Synchronizuje RZADSZY, uśredniony wyciąg z lokalnych próbek płynności
/// jazdy (patrz ShiftMotionSamplingService) do Firestore, żeby instruktor/
/// administrator mógł podejrzeć wykres cudzej służby — pełna, gęsta
/// rozdzielczość (co 2s) zostaje wyłącznie lokalnie na telefonie
/// maszynisty (używana, gdy to WŁASNA służba). Kilkugodzinna służba przy
/// 2-sekundowych koszykach dałaby zbyt duży dokument (bliski limitowi 1MB),
/// więc do chmury trafia dodatkowo przerzedzona wersja (co [_syncBucketSeconds]).
class ShiftMotionSampleSyncService {
  ShiftMotionSampleSyncService({FirebaseFirestore? firestore, SyncOutboxService? outbox})
      : _outbox = outbox ?? SyncOutboxService(firestore: firestore);

  final SyncOutboxService _outbox;
  final _repository = ShiftMotionSampleRepository();

  static const _syncBucketSeconds = 15;

  Future<void> sync({required String shiftId, required String uid, required String line}) async {
    final samples = await _repository.getSamplesForShift(shiftId);
    if (samples.isEmpty) return;

    final startMs = samples.first.timestampMs;
    final coarse = <int, List<double>>{};
    for (final s in samples) {
      final bucket = ((s.timestampMs - startMs) / 1000 / _syncBucketSeconds).floor();
      coarse.putIfAbsent(bucket, () => []).add(s.avgMagnitude);
    }
    final points = coarse.entries.map((entry) {
      final values = entry.value;
      final avg = values.reduce((a, b) => a + b) / values.length;
      final min = values.reduce((a, b) => a < b ? a : b);
      final max = values.reduce((a, b) => a > b ? a : b);
      return {
        't': entry.key * _syncBucketSeconds,
        'avg': avg,
        'min': min,
        'max': max,
      };
    }).toList()
      ..sort((a, b) => (a['t'] as int).compareTo(b['t'] as int));

    await _outbox.setOrQueue(
      collection: 'shift_motion_samples',
      docId: shiftId,
      payload: {
        'shiftId': shiftId,
        'uid': uid,
        'line': line,
        'samples': points,
        'syncedAt': DateTime.now().toIso8601String(),
      },
    );
  }

  Future<List<({int t, double avg, double min, double max})>> fetchSynced(String shiftId) async {
    final doc = await FirebaseFirestore.instance.collection('shift_motion_samples').doc(shiftId).get();
    final data = doc.data();
    if (data == null) return [];
    final samples = (data['samples'] as List?) ?? [];
    return samples
        .map(
          (s) => (
            t: (s['t'] as num).toInt(),
            avg: (s['avg'] as num).toDouble(),
            min: (s['min'] as num).toDouble(),
            max: (s['max'] as num).toDouble(),
          ),
        )
        .toList();
  }
}
