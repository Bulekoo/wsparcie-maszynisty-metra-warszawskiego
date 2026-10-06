import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../data/database_helper.dart';

/// Co zrobić z zapisem, który się nie powiódł — patrz [classifyOutboxFailure].
enum OutboxFailure {
  /// Chwilowy problem (brak sieci, serwer niedostępny) — zostaw w kolejce i
  /// przerwij bieżący flush, bo kolejne wiersze i tak by nie przeszły.
  networkDown,

  /// Błąd tego konkretnego wiersza, który może minąć (np. `update` dokumentu,
  /// którego własny `set` wciąż czeka wcześniej w kolejce) — zostaw w kolejce,
  /// ale próbuj dalej z następnymi wierszami.
  retryLater,

  /// Serwer odrzucił ten zapis na stałe — ponawianie go co 2 minuty do końca
  /// świata nic nie zmieni, więc wiersz trzeba wyrzucić z kolejki.
  dropPermanently,
}

/// Rozróżnia błędy trwałe od chwilowych. Bez tego wiersz, któremu reguły
/// Firestore odmówiły (np. administrator cofnął zatwierdzenie konta, albo
/// na urządzeniu zalogował się inny użytkownik — tabela nie jest per-user),
/// był ponawiany w nieskończoność przy każdym flush().
///
/// `not-found` celowo NIE jest trwałe: `update` na dokumencie, którego `set`
/// jeszcze nie dotarł (czeka wcześniej w tej samej kolejce), dostaje właśnie
/// not-found i ma zadziałać dopiero po udanym `set` — patrz opis kolejności
/// w [SyncOutboxService].
OutboxFailure classifyOutboxFailure(Object error) {
  if (error is TimeoutException) return OutboxFailure.networkDown;
  if (error is FirebaseException) {
    switch (error.code) {
      case 'unavailable':
      case 'deadline-exceeded':
        return OutboxFailure.networkDown;
      case 'permission-denied':
      case 'invalid-argument':
        return OutboxFailure.dropPermanently;
    }
  }
  return OutboxFailure.retryLater;
}

/// Kolejka odroczonych zapisów do Firestore dla usług "best-effort" (patrz
/// RunConfirmationSyncService/MotionDetectionEventSyncService) — próbuje
/// zapisać od razu, a jeśli się nie uda (brak sieci), zamiast po prostu
/// tracić zapis, dokłada go do lokalnej tabeli [sync_outbox] i próbuje
/// ponownie przy najbliższej okazji ([flush], wołane przy powrocie appki na
/// pierwszy plan i okresowo — patrz main.dart).
///
/// Kolejność ma znaczenie: [flush] przetwarza wiersze w kolejności FIFO
/// (rosnące id) i kontynuuje mimo błędu pojedynczego wiersza — dzięki temu
/// np. `markCorrected` na dokumencie, który jeszcze nie dotarł (bo jego
/// własny `push` wciąż czeka w kolejce), poprawnie zostaje w kolejce i
/// zadziała dopiero PO tym, jak wcześniej dodany `push` się powiedzie.
///
/// Bez sieci SDK Firestore nie rzuca błędu, tylko trzyma zapis w pamięci i
/// kończy Future dopiero po odzyskaniu zasięgu — na webie (bez trwałości)
/// zamknięcie karty w tym czasie gubi zapis, a wywołujący `await` wisi.
/// Dlatego każda próba ma limit czasu [_writeTimeout]: po jego przekroczeniu
/// zapis ląduje w lokalnej kolejce (to właśnie scenariusz, dla którego ta
/// kolejka powstała). Jeśli SDK mimo wszystko dośle tamten zapis później,
/// drugi `set` z tym samym docId i ładunkiem jest nieszkodliwy.
class SyncOutboxService {
  SyncOutboxService({FirebaseFirestore? firestore}) : _injectedFirestore = firestore;

  static const _writeTimeout = Duration(seconds: 10);

  final FirebaseFirestore? _injectedFirestore;
  bool _flushing = false;

  // Leniwy dostęp — patrz ShiftRepository: ten serwis powstaje pośrednio już
  // w inicjalizatorze pola ShiftProvider (przez ShiftMotionSampleSyncService),
  // więc rozwiązywanie FirebaseFirestore.instance w konstruktorze wywracało
  // samo utworzenie providera, zanim cokolwiek sięgnęło do sieci.
  FirebaseFirestore get _firestore => _injectedFirestore ?? FirebaseFirestore.instance;

  Future<void> setOrQueue({
    required String collection,
    required String docId,
    required Map<String, dynamic> payload,
  }) async {
    try {
      await _firestore.collection(collection).doc(docId).set(payload).timeout(_writeTimeout);
    } catch (e) {
      // Odmowa na stałe nie stanie się sukcesem po dołożeniu do kolejki —
      // kolejkujemy tylko to, co ma szansę przejść później.
      if (classifyOutboxFailure(e) == OutboxFailure.dropPermanently) return;
      await _enqueue(collection: collection, docId: docId, operation: 'set', payload: payload);
    }
  }

  Future<void> updateOrQueue({
    required String collection,
    required String docId,
    required Map<String, dynamic> payload,
  }) async {
    try {
      await _firestore.collection(collection).doc(docId).update(payload).timeout(_writeTimeout);
    } catch (e) {
      if (classifyOutboxFailure(e) == OutboxFailure.dropPermanently) return;
      await _enqueue(collection: collection, docId: docId, operation: 'update', payload: payload);
    }
  }

  Future<void> _enqueue({
    required String collection,
    required String docId,
    required String operation,
    required Map<String, dynamic> payload,
  }) async {
    final db = await DatabaseHelper.instance.database;
    await db.insert('sync_outbox', {
      'collection': collection,
      'docId': docId,
      'operation': operation,
      'payload': jsonEncode(payload),
      'createdAt': DateTime.now().toIso8601String(),
    });
  }

  /// Próbuje zrealizować wszystkie oczekujące zapisy, w kolejności FIFO —
  /// udane usuwa z kolejki, odrzucone na stałe też (patrz
  /// [classifyOutboxFailure]), chwilowo nieudane zostawia i przechodzi dalej.
  /// Przy braku sieci przerywa serię od razu, zamiast czekać po
  /// [_writeTimeout] na każdym wierszu z osobna.
  ///
  /// Timer okresowy i powrót na pierwszy plan (main.dart) potrafią wywołać
  /// flush równolegle — drugi przebieg w trakcie pierwszego wysyłałby te
  /// same wiersze drugi raz, więc po prostu się wycofuje.
  Future<void> flush() async {
    if (_flushing) return;
    _flushing = true;
    try {
      final db = await DatabaseHelper.instance.database;
      final rows = await db.query('sync_outbox', orderBy: 'id ASC');
      for (final row in rows) {
        final collection = row['collection'] as String;
        final docId = row['docId'] as String;
        final operation = row['operation'] as String;
        final payload = jsonDecode(row['payload'] as String) as Map<String, dynamic>;
        var done = false;
        try {
          final doc = _firestore.collection(collection).doc(docId);
          if (operation == 'update') {
            await doc.update(payload).timeout(_writeTimeout);
          } else {
            await doc.set(payload).timeout(_writeTimeout);
          }
          done = true;
        } catch (e) {
          switch (classifyOutboxFailure(e)) {
            case OutboxFailure.networkDown:
              return;
            case OutboxFailure.retryLater:
              break;
            case OutboxFailure.dropPermanently:
              done = true;
          }
        }
        if (done) {
          await db.delete('sync_outbox', where: 'id = ?', whereArgs: [row['id']]);
        }
      }
    } finally {
      _flushing = false;
    }
  }
}
