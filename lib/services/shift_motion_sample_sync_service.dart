import 'package:cloud_firestore/cloud_firestore.dart';

import '../data/repositories/shift_motion_sample_repository.dart';
import '../models/shift_motion_sample.dart';
import 'sync_outbox_service.dart';

/// Zsynchronizowany wyciąg próbek: punkty wykresu plus chwila PIERWSZEJ
/// lokalnej próbki czujnika ([startMs]), względem której liczone jest ich
/// `t`. Bez niej ekran cudzej służby brał jako odniesienie znaczników stacji
/// `shift.startedAt`, a nagrywanie ruchu startuje później (pytanie o zgodę
/// na czujnik, włączenie auto-wykrywania w trakcie) — pionowe linie stacji
/// rozjeżdżały się z krzywą o tę różnicę. Null wyłącznie dla dokumentów
/// zapisanych przed dodaniem pola (wtedy zostaje stary fallback).
typedef SyncedMotionSamples = ({int? startMs, List<({int t, double avg, double min, double max})> points});

const _syncBucketSeconds = 15;

/// Czysta część [ShiftMotionSampleSyncService.sync] (bez SQLite/Firestore —
/// testowalna jednostkowo): przerzedza lokalne próbki do koszyków po
/// [_syncBucketSeconds] i buduje dokument, w którym `t` liczy się od
/// pierwszej próbki ([startMs] w dokumencie). [samples] muszą być
/// posortowane rosnąco po czasie (tak zwraca je repozytorium).
Map<String, dynamic> buildSyncedMotionPayload({
  required String shiftId,
  required String uid,
  required String line,
  required List<ShiftMotionSample> samples,
  required DateTime syncedAt,
}) {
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

  return {
    'shiftId': shiftId,
    'uid': uid,
    'line': line,
    'startMs': startMs,
    'samples': points,
    'syncedAt': syncedAt.toIso8601String(),
  };
}

/// Odwrotność [buildSyncedMotionPayload] — toleruje stare dokumenty bez
/// `startMs` i brak `samples`.
SyncedMotionSamples parseSyncedMotionSamples(Map<String, dynamic>? data) {
  if (data == null) return (startMs: null, points: const []);
  final samples = (data['samples'] as List?) ?? [];
  return (
    startMs: (data['startMs'] as num?)?.toInt(),
    points: samples
        .map(
          (s) => (
            t: (s['t'] as num).toInt(),
            avg: (s['avg'] as num).toDouble(),
            min: (s['min'] as num).toDouble(),
            max: (s['max'] as num).toDouble(),
          ),
        )
        .toList(),
  );
}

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

  Future<void> sync({required String shiftId, required String uid, required String line}) async {
    final samples = await _repository.getSamplesForShift(shiftId);
    if (samples.isEmpty) return;

    await _outbox.setOrQueue(
      collection: 'shift_motion_samples',
      docId: shiftId,
      payload: buildSyncedMotionPayload(
        shiftId: shiftId,
        uid: uid,
        line: line,
        samples: samples,
        syncedAt: DateTime.now(),
      ),
    );
  }

  Future<SyncedMotionSamples> fetchSynced(String shiftId) async {
    final doc = await FirebaseFirestore.instance.collection('shift_motion_samples').doc(shiftId).get();
    return parseSyncedMotionSamples(doc.data());
  }
}
