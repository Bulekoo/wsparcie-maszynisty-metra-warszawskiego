import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/special_order.dart';

/// Ile czekamy na potwierdzenie zapisu z serwera. Rozkaz szczególny to
/// dokument, na którym obie strony muszą polegać: „wydany" ma znaczyć, że
/// maszynista go zobaczy, a „potwierdzony" — że dyspozytor to widzi. Firestore
/// bez sieci nie zgłasza błędu, tylko czeka, więc bez limitu ekran udawałby
/// sukces (albo wisiał) dokładnie wtedy, gdy trzeba wrócić do radia.
const specialOrderWriteTimeout = Duration(seconds: 12);

/// Komunikat po nieudanym zapisie — czysta funkcja, do testów.
String describeSpecialOrderError(Object error) {
  if (error is TimeoutException) {
    return 'Brak odpowiedzi serwera (brak sieci?). Nie wiadomo, czy zapis doszedł — '
        'sprawdź listę rozkazów, zanim powtórzysz.';
  }
  if (error is FirebaseException) {
    return switch (error.code) {
      'permission-denied' => 'Brak uprawnień do tej operacji na rozkazie.',
      'unavailable' => 'Brak sieci — spróbuj ponownie.',
      'not-found' => 'Tego rozkazu nie ma już w bazie.',
      _ => 'Nie udało się zapisać (${error.code}).',
    };
  }
  return 'Nie udało się zapisać: $error';
}

/// Rozkazy szczególne w Firestore (`special_orders`).
///
/// Zapisy idą wprost do serwera, bez kolejki offline: wydanie i potwierdzenie
/// rozkazu mają sens tylko wtedy, gdy druga strona je widzi — zakolejkowane
/// „potwierdzenie", które dojdzie za kwadrans, byłoby gorsze niż jawny błąd.
class SpecialOrderSyncService {
  SpecialOrderSyncService({FirebaseFirestore? firestore}) : _injectedFirestore = firestore;

  final FirebaseFirestore? _injectedFirestore;

  FirebaseFirestore get _firestore => _injectedFirestore ?? FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _collection => _firestore.collection('special_orders');

  List<SpecialOrder> _sorted(QuerySnapshot<Map<String, dynamic>> snapshot) {
    final orders = [for (final d in snapshot.docs) SpecialOrder.fromFirestore(d.id, d.data())];
    // Sortowanie po stronie klienta: zapytania filtrują po jednym polu, więc
    // nie wymagają indeksu złożonego (a więc i jego wdrażania).
    orders.sort((a, b) => b.issuedAt.compareTo(a.issuedAt));
    return orders;
  }

  /// Wydaje rozkaz i zwraca id dokumentu. Rozkaz musi mieć status
  /// [SpecialOrderStatus.issued] — reguły odrzucą wszystko inne.
  Future<String> issue(SpecialOrder order) async {
    final ref = await _collection.add(order.toFirestore()).timeout(specialOrderWriteTimeout);
    return ref.id;
  }

  /// Maszynista potwierdza treść i odbiór („Otrzymał …, godz. …").
  Future<void> acknowledge(String id, {required String receiverName, required DateTime at}) => _collection
      .doc(id)
      .update({
        'status': SpecialOrderStatus.acknowledged.code,
        'acknowledgedByName': receiverName,
        'acknowledgedAt': Timestamp.fromDate(at),
      })
      .timeout(specialOrderWriteTimeout);

  /// Wydający odwołuje rozkaz. Treść zostaje do wglądu u obu stron.
  Future<void> revoke(
    String id, {
    required String byUid,
    required String byName,
    required DateTime at,
    String reason = '',
  }) => _collection
      .doc(id)
      .update({
        'status': SpecialOrderStatus.revoked.code,
        'revokedByUid': byUid,
        'revokedByName': byName,
        'revokedAt': Timestamp.fromDate(at),
        'revokeReason': reason,
      })
      .timeout(specialOrderWriteTimeout);

  /// Rozkazy adresowane do maszynisty — na żywo, najnowsze pierwsze.
  Stream<List<SpecialOrder>> watchForRecipient(String uid) =>
      _collection.where('recipientUid', isEqualTo: uid).snapshots().map(_sorted);

  /// Rozkazy wydane danego dnia (yyyy-MM-dd) — tablica wydającego, na żywo.
  Stream<List<SpecialOrder>> watchIssuedOn(String orderDate) =>
      _collection.where('orderDate', isEqualTo: orderDate).snapshots().map(_sorted);

  Future<SpecialOrder?> get(String id) async {
    final doc = await _collection.doc(id).get();
    final data = doc.data();
    return data == null ? null : SpecialOrder.fromFirestore(doc.id, data);
  }
}
