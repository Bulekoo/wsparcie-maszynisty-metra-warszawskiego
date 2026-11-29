import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/special_order.dart';

/// Ile czekamy na potwierdzenie zapisu z serwera. Rozkaz szczególny to
/// dokument, na którym obie strony muszą polegać: „wydany" ma znaczyć, że
/// maszynista go zobaczy, a „potwierdzony" — że dyspozytor to widzi. Bez
/// limitu ekran wisiałby dokładnie wtedy, gdy trzeba wrócić do radia.
const specialOrderWriteTimeout = Duration(seconds: 12);

/// Rozkazu nie da się już potwierdzić, bo wydający zdążył go odwołać.
/// Osobny typ, żeby ekran maszynisty pokazał odwołanie, a nie „błąd zapisu".
class SpecialOrderRevokedException implements Exception {
  const SpecialOrderRevokedException();

  @override
  String toString() => 'Rozkaz został odwołany';
}

/// Lista rozkazów razem z informacją, czy serwer potwierdził jej aktualność.
class SpecialOrdersSnapshot {
  final List<SpecialOrder> orders;

  /// Lista pochodzi z pamięci urządzenia: nie ma połączenia z serwerem
  /// (albo pierwsze pobranie jeszcze trwa). Rozkazy wydane, potwierdzone lub
  /// odwołane od ostatniego połączenia NIE są na niej widoczne — pusta lista
  /// z pamięci nie znaczy „brak rozkazów", a „Czeka na potwierdzenie" może
  /// być już nieaktualne. Firestore nie zgłasza utraty sieci błędem
  /// strumienia, tylko milknie; to pole jest jedynym sygnałem.
  final bool fromCache;

  const SpecialOrdersSnapshot(this.orders, {required this.fromCache});
}

/// Komunikat po nieudanym zapisie — czysta funkcja, do testów.
String describeSpecialOrderError(Object error) {
  const unknownOutcome = 'Brak odpowiedzi serwera (brak sieci?). Nie wiadomo, czy zapis doszedł — '
      'sprawdź listę rozkazów, zanim powtórzysz.';
  if (error is TimeoutException) return unknownOutcome;
  if (error is SpecialOrderRevokedException) {
    return 'Ten rozkaz został w międzyczasie odwołany — nie obowiązuje.';
  }
  if (error is FirebaseException) {
    return switch (error.code) {
      'permission-denied' => 'Brak uprawnień do tej operacji na rozkazie.',
      'unavailable' => 'Brak sieci — spróbuj ponownie.',
      'deadline-exceeded' => unknownOutcome,
      'not-found' => 'Tego rozkazu nie ma już w bazie.',
      _ => 'Nie udało się zapisać (${error.code}).',
    };
  }
  return 'Nie udało się zapisać: $error';
}

/// Rozkazy szczególne w Firestore (`special_orders`).
///
/// Każdy zapis idzie TRANSAKCJĄ, nie zwykłym set/update. Zwykły zapis
/// Firestore trafia najpierw do lokalnej kolejki i od razu pojawia się w
/// nasłuchach tego urządzenia — bez sieci dyspozytor widziałby na tablicy
/// rozkaz „Czeka na potwierdzenie", którego maszynista nigdy nie dostał, a
/// maszynista „Potwierdzony", o którym dyspozytor nie wie; taki zapis
/// doszedłby potem sam, po kwadransie, bez niczyjej wiedzy. Transakcja
/// niczego nie zapisuje lokalnie: albo serwer ją przyjął (i dopiero wtedy
/// widzą ją nasłuchy), albo kończy się błędem. Dzięki temu lista rozkazów
/// zawsze pokazuje stan z serwera — także po przekroczonym limicie czasu,
/// gdy wynik zapisu jest nieznany.
class SpecialOrderSyncService {
  SpecialOrderSyncService({FirebaseFirestore? firestore}) : _injectedFirestore = firestore;

  final FirebaseFirestore? _injectedFirestore;

  FirebaseFirestore get _firestore => _injectedFirestore ?? FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _collection => _firestore.collection('special_orders');

  SpecialOrdersSnapshot _snapshot(QuerySnapshot<Map<String, dynamic>> snapshot) {
    final orders = [for (final d in snapshot.docs) SpecialOrder.fromFirestore(d.id, d.data())];
    // Sortowanie po stronie klienta: zapytania filtrują po jednym polu, więc
    // nie wymagają indeksu złożonego (a więc i jego wdrażania).
    orders.sort((a, b) => b.issuedAt.compareTo(a.issuedAt));
    return SpecialOrdersSnapshot(orders, fromCache: snapshot.metadata.isFromCache);
  }

  // includeMetadataChanges: bez tego przejście „z pamięci" → „z serwera" (i
  // z powrotem, po utracie sieci) nie daje zdarzenia, gdy lista się nie
  // zmieniła — a właśnie tę zmianę ekrany muszą pokazać.
  Stream<SpecialOrdersSnapshot> _watch(Query<Map<String, dynamic>> query) =>
      query.snapshots(includeMetadataChanges: true).map(_snapshot);

  Future<T> _transaction<T>(Future<T> Function(Transaction tx) body) => _firestore
      .runTransaction<T>(body, timeout: specialOrderWriteTimeout)
      // Limit po stronie Darta na wypadek, gdyby natywny nie zadziałał —
      // odrobinę dłuższy, żeby pierwszeństwo miał błąd z SDK (ma kod).
      .timeout(specialOrderWriteTimeout + const Duration(seconds: 2));

  static FirebaseException _notFound() =>
      FirebaseException(plugin: 'cloud_firestore', code: 'not-found', message: 'Rozkazu nie ma w bazie');

  /// Nowy identyfikator rozkazu — do [issue] z parametrem `id`. Powstaje na
  /// urządzeniu, bez połączenia z serwerem.
  String newOrderId() => _collection.doc().id;

  /// Wydaje rozkaz i zwraca id dokumentu. Rozkaz musi mieć status
  /// [SpecialOrderStatus.issued] — reguły odrzucą wszystko inne.
  ///
  /// Z podanym [id] (z [newOrderId]) wydanie jest bezpieczne do ponowienia:
  /// jeśli rozkaz o tym id już jest na serwerze (poprzednia próba doszła mimo
  /// przekroczonego limitu czasu), NIC nie jest zapisywane — zostaje
  /// pierwotna treść, także gdy [order] różni się od niej. Wywołujący, który
  /// zmienił treść po nieznanym wyniku, musi więc najpierw sprawdzić stan
  /// ([get] z `fromServer`), a nową treść wydać pod nowym id.
  Future<String> issue(SpecialOrder order, {String? id}) async {
    final ref = id == null ? _collection.doc() : _collection.doc(id);
    final data = order.toFirestore();
    await _transaction<void>((tx) async {
      if (id != null && (await tx.get(ref)).exists) return;
      tx.set(ref, data);
    });
    return ref.id;
  }

  /// Maszynista potwierdza treść i odbiór („Otrzymał …, godz. …").
  ///
  /// Bezpieczne do ponowienia: jeśli rozkaz jest już potwierdzony (np.
  /// poprzednia próba doszła mimo przekroczonego limitu czasu), kończy się
  /// powodzeniem bez drugiego zapisu. Odwołany rozkaz zgłasza
  /// [SpecialOrderRevokedException].
  Future<void> acknowledge(String id, {required String receiverName, required DateTime at}) {
    final ref = _collection.doc(id);
    return _transaction<void>((tx) async {
      final snapshot = await tx.get(ref);
      final data = snapshot.data();
      if (data == null) throw _notFound();
      final status = SpecialOrder.fromFirestore(snapshot.id, data).status;
      if (status == SpecialOrderStatus.acknowledged) return;
      if (status == SpecialOrderStatus.revoked) throw const SpecialOrderRevokedException();
      tx.update(ref, {
        'status': SpecialOrderStatus.acknowledged.code,
        'acknowledgedByName': receiverName,
        'acknowledgedAt': Timestamp.fromDate(at),
      });
    });
  }

  /// Wydający odwołuje rozkaz. Treść zostaje do wglądu u obu stron.
  /// Ponowienie po nieznanym wyniku jest bezpieczne: już odwołany rozkaz
  /// nie jest odwoływany drugi raz (zostaje pierwszy podpis i godzina).
  Future<void> revoke(
    String id, {
    required String byUid,
    required String byName,
    required DateTime at,
    String reason = '',
  }) {
    final ref = _collection.doc(id);
    return _transaction<void>((tx) async {
      final snapshot = await tx.get(ref);
      final data = snapshot.data();
      if (data == null) throw _notFound();
      if (SpecialOrder.fromFirestore(snapshot.id, data).status == SpecialOrderStatus.revoked) return;
      tx.update(ref, {
        'status': SpecialOrderStatus.revoked.code,
        'revokedByUid': byUid,
        'revokedByName': byName,
        'revokedAt': Timestamp.fromDate(at),
        'revokeReason': reason,
      });
    });
  }

  /// Rozkazy adresowane do maszynisty — na żywo, najnowsze pierwsze, z
  /// informacją, czy lista jest potwierdzona przez serwer.
  Stream<SpecialOrdersSnapshot> watchSnapshotsForRecipient(String uid) =>
      _watch(_collection.where('recipientUid', isEqualTo: uid));

  /// Rozkazy wydane danego dnia (yyyy-MM-dd) — tablica wydającego, na żywo,
  /// z informacją, czy lista jest potwierdzona przez serwer.
  Stream<SpecialOrdersSnapshot> watchSnapshotsIssuedOn(String orderDate) =>
      _watch(_collection.where('orderDate', isEqualTo: orderDate));

  /// Sama lista rozkazów maszynisty (bez informacji o połączeniu).
  Stream<List<SpecialOrder>> watchForRecipient(String uid) => watchSnapshotsForRecipient(uid).map((s) => s.orders);

  /// Sama lista rozkazów z dnia (bez informacji o połączeniu).
  Stream<List<SpecialOrder>> watchIssuedOn(String orderDate) => watchSnapshotsIssuedOn(orderDate).map((s) => s.orders);

  /// Stan rozkazu. Z [fromServer] pomija lokalną pamięć Firestore i kończy
  /// się błędem bez sieci — do rozstrzygania „czy zapis doszedł".
  Future<SpecialOrder?> get(String id, {bool fromServer = false}) async {
    final doc = await _collection.doc(id).get(fromServer ? const GetOptions(source: Source.server) : null);
    final data = doc.data();
    return data == null ? null : SpecialOrder.fromFirestore(doc.id, data);
  }
}
