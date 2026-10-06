import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/shift_motion_sample.dart';
import 'package:maszynista_metra/services/shift_motion_sample_sync_service.dart';

ShiftMotionSample _sample(int timestampMs, double value) => ShiftMotionSample(
      shiftId: 's1',
      timestampMs: timestampMs,
      avgMagnitude: value,
      minMagnitude: value,
      maxMagnitude: value,
    );

void main() {
  // Służba zaczęta o 05:00:00, nagrywanie czujnika dopiero o 05:03:40
  // (pytanie o zgodę) — dokładnie ten rozjazd, który psuł znaczniki stacji
  // na wykresie instruktora.
  final shiftStartedAt = DateTime(2026, 1, 1, 5, 0, 0);
  final firstSampleAt = DateTime(2026, 1, 1, 5, 3, 40);
  final firstMs = firstSampleAt.millisecondsSinceEpoch;

  List<ShiftMotionSample> samples() => [
        for (var s = 0; s <= 60; s += 2) _sample(firstMs + s * 1000, s < 10 ? 1.0 : 0.05),
      ];

  test('dokument niesie startMs = czas PIERWSZEJ próbki, a t punktów liczy się od niego', () {
    final payload = buildSyncedMotionPayload(
      shiftId: 's1',
      uid: 'u1',
      line: 'M1',
      samples: samples(),
      syncedAt: DateTime(2026, 1, 1, 12),
    );

    expect(payload['startMs'], firstMs);
    expect(payload['startMs'], isNot(shiftStartedAt.millisecondsSinceEpoch));
    final points = payload['samples'] as List;
    expect((points.first as Map)['t'], 0);
    expect((points.last as Map)['t'], 60);
  });

  test('parse odtwarza startMs i punkty z dokumentu', () {
    final payload = buildSyncedMotionPayload(
      shiftId: 's1',
      uid: 'u1',
      line: 'M1',
      samples: samples(),
      syncedAt: DateTime(2026, 1, 1, 12),
    );

    final parsed = parseSyncedMotionSamples(payload);

    expect(parsed.startMs, firstMs);
    expect(DateTime.fromMillisecondsSinceEpoch(parsed.startMs!), firstSampleAt);
    expect(parsed.points, hasLength(5)); // 0..60s po 15s = koszyki 0,15,30,45,60
    expect(parsed.points.first.t, 0);
    expect(parsed.points.first.max, 1.0);
    expect(parsed.points.last.t, 60);
  });

  test('stary dokument bez startMs daje null (ekran spada do shift.startedAt)', () {
    final parsed = parseSyncedMotionSamples({
      'shiftId': 's1',
      'samples': [
        {'t': 0, 'avg': 0.1, 'min': 0.0, 'max': 0.2},
      ],
    });

    expect(parsed.startMs, isNull);
    expect(parsed.points, hasLength(1));
  });

  test('brak dokumentu daje pusty wynik bez wyjątku', () {
    final parsed = parseSyncedMotionSamples(null);

    expect(parsed.startMs, isNull);
    expect(parsed.points, isEmpty);
  });
}
