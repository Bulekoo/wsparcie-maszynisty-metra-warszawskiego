import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:maszynista_metra/models/special_order.dart';
import 'package:maszynista_metra/models/special_order_template.dart';
import 'package:maszynista_metra/services/special_order_sync_service.dart';

/// Wspólne dane i atrapy do testów rozkazów szczególnych po stronie
/// maszynisty (provider, bramka, lista). Plik bez `_test` w nazwie — sam nie
/// jest uruchamiany.

/// Rozkaz dla maszynisty `masz1` (Kowalski), wydany przez `dysp1` (Nowak)
/// 29.11.2026 o 14:05, o ile nie podano inaczej.
SpecialOrder testOrder({
  SpecialOrderKind kind = SpecialOrderKind.s,
  String number = '7',
  String recipientUid = 'masz1',
  String orderDate = '2026-11-29',
  DateTime? issuedAt,
  List<SpecialOrderClause>? clauses,
}) =>
    SpecialOrder(
      kind: kind,
      templateVersion: specialOrderTemplateFor(kind).version,
      place: SpecialOrderPlace.m1,
      number: number,
      trainLabel: '5/23',
      orderDate: orderDate,
      clauses: clauses ??
          [
            SpecialOrderClause.fromTemplate(
              specialOrderTemplateFor(kind),
              kind == SpecialOrderKind.s ? 's1b' : 'o1c',
            ),
          ],
      issuedByUid: 'dysp1',
      issuedByName: 'Nowak',
      issuedAt: issuedAt ?? DateTime(2026, 11, 29, 14, 5),
      recipientUid: recipientUid,
      recipientName: 'Kowalski',
    );

/// Rozkaz taki, jakim oddałby go Firestore — z identyfikatorem dokumentu.
/// Do migawek składanych w teście ręcznie ([serverSnapshot], [cacheSnapshot]).
SpecialOrder storedOrder(String id, SpecialOrder order) => SpecialOrder.fromFirestore(id, order.toFirestore());

/// Migawka potwierdzona przez serwer.
SpecialOrdersSnapshot serverSnapshot(List<SpecialOrder> orders) => SpecialOrdersSnapshot(orders, fromCache: false);

/// Migawka z pamięci urządzenia — tak Firestore odpowiada bez połączenia
/// (i przez chwilę po starcie, zanim serwer odpowie).
SpecialOrdersSnapshot cacheSnapshot(List<SpecialOrder> orders) => SpecialOrdersSnapshot(orders, fromCache: true);

/// Serwis na FakeFirebaseFirestore, w którym test decyduje, co stanie się z
/// potwierdzeniem (brak sieci, zapis „doszedł, ale bez odpowiedzi", zapis w
/// toku), z odczytem stanu rozkazu i ze strumieniem rozkazów (błąd nasłuchu,
/// lista z pamięci urządzenia).
class ScriptedSpecialOrderService extends SpecialOrderSyncService {
  ScriptedSpecialOrderService(FakeFirebaseFirestore firestore) : super(firestore: firestore);

  /// Gdy ustawione — zastępuje potwierdzenie; `real` wykonuje prawdziwy zapis.
  Future<void> Function(Future<void> Function() real)? onAcknowledge;

  /// Gdy ustawione — zastępuje strumień rozkazów adresata. Atrapa Firestore
  /// zawsze twierdzi, że migawka jest z serwera, więc „listę z pamięci
  /// urządzenia" da się pokazać tylko tędy.
  Stream<SpecialOrdersSnapshot> Function(String uid)? onWatch;

  /// Gdy ustawione — zastępuje odczyt stanu rozkazu.
  Future<SpecialOrder?> Function(String id)? onGet;

  int acknowledgeCalls = 0;
  int watchCalls = 0;

  /// Parametr `fromServer` kolejnych odczytów stanu — testy sprawdzają, że
  /// rozstrzyganie „co przyjął serwer" nie czyta pamięci urządzenia.
  final List<bool> getFromServer = [];

  @override
  Future<void> acknowledge(String id, {required String receiverName, required DateTime at}) {
    acknowledgeCalls++;
    Future<void> real() => super.acknowledge(id, receiverName: receiverName, at: at);
    final hook = onAcknowledge;
    return hook == null ? real() : hook(real);
  }

  @override
  Stream<SpecialOrdersSnapshot> watchSnapshotsForRecipient(String uid) {
    watchCalls++;
    final hook = onWatch;
    return hook == null ? super.watchSnapshotsForRecipient(uid) : hook(uid);
  }

  @override
  Future<SpecialOrder?> get(String id, {bool fromServer = false}) {
    getFromServer.add(fromServer);
    final hook = onGet;
    // Atrapa Firestore nie rozróżnia źródeł — sam odczyt idzie bez opcji.
    return hook == null ? super.get(id) : hook(id);
  }
}
