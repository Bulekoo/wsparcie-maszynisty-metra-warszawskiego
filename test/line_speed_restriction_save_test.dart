import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/line_speed_restriction.dart';
import 'package:maszynista_metra/services/line_speed_restriction_sync_service.dart';
import 'package:maszynista_metra/utils/station_direction.dart';

LineSpeedRestriction _restriction() => LineSpeedRestriction(
      id: '',
      line: 'M1',
      fromStationCode: 'A7',
      toStationCode: 'A8',
      segmentCode: 'A7-A8',
      track: StationTrack.ascending,
      speedKmh: 40,
      reason: 'test',
      reportedByUid: 'u1',
      reportedByName: 'Jan Testowy',
      reportedByRole: 'maszynista',
      createdAt: DateTime(2026, 10, 7, 8),
    );

void main() {
  test('F008: timeout zapisu jest nazwany po imieniu — bez udawania sukcesu', () {
    final msg = describeRestrictionSaveError(TimeoutException('x', restrictionSaveTimeout));
    expect(msg, contains('nie zostało potwierdzone'));
    expect(msg, isNot(contains('zapisane.')));
  });

  test('permission-denied i brak sieci dostają osobne, uczciwe komunikaty', () {
    expect(
      describeRestrictionSaveError(FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied')),
      contains('Brak uprawnień'),
    );
    expect(
      describeRestrictionSaveError(FirebaseException(plugin: 'cloud_firestore', code: 'unavailable')),
      contains('Brak sieci'),
    );
    expect(describeRestrictionSaveError(StateError('boom')), contains('Nie udało się zapisać'));
  });

  test('create zapisuje dokument, gdy Firestore odpowiada (ścieżka szczęśliwa z limitem czasu)', () async {
    final firestore = FakeFirebaseFirestore();
    final service = LineSpeedRestrictionSyncService(firestore: firestore);

    await service.create(_restriction());

    final docs = await firestore.collection('line_speed_restrictions').get();
    expect(docs.docs, hasLength(1));
    expect(docs.docs.single.data()['status'], 'pending');
    expect(restrictionSaveTimeout.inSeconds, lessThanOrEqualTo(15),
        reason: 'przycisk nie może wisieć w "Zapisywanie..." dłużej niż kilkanaście sekund');
  });
}
