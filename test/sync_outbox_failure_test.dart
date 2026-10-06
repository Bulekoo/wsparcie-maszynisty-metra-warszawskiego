import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/services/sync_outbox_service.dart';

FirebaseException _firestore(String code) => FirebaseException(plugin: 'cloud_firestore', code: code);

void main() {
  group('F069: klasyfikacja błędów kolejki outbox', () {
    test('permission-denied i invalid-argument są trwałe — wiersz ma wylecieć z kolejki', () {
      // Administrator cofnął zatwierdzenie konta / inny użytkownik na tym
      // urządzeniu: ten sam ładunek będzie odrzucany w nieskończoność.
      expect(classifyOutboxFailure(_firestore('permission-denied')), OutboxFailure.dropPermanently);
      expect(classifyOutboxFailure(_firestore('invalid-argument')), OutboxFailure.dropPermanently);
    });

    test('brak sieci (timeout, unavailable) przerywa flush, ale nie kasuje wiersza', () {
      expect(classifyOutboxFailure(TimeoutException('set')), OutboxFailure.networkDown);
      expect(classifyOutboxFailure(_firestore('unavailable')), OutboxFailure.networkDown);
      expect(classifyOutboxFailure(_firestore('deadline-exceeded')), OutboxFailure.networkDown);
    });

    test('not-found przy update NIE jest trwałe — czeka na wcześniejszy set tego samego dokumentu', () {
      expect(classifyOutboxFailure(_firestore('not-found')), OutboxFailure.retryLater);
    });

    test('nieznane błędy zostają w kolejce do następnej próby', () {
      expect(classifyOutboxFailure(_firestore('internal')), OutboxFailure.retryLater);
      expect(classifyOutboxFailure(StateError('x')), OutboxFailure.retryLater);
    });
  });
}
