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

/// Serwis na FakeFirebaseFirestore, w którym test decyduje, co stanie się z
/// potwierdzeniem (brak sieci, zapis „doszedł, ale bez odpowiedzi", zapis w
/// toku) i ze strumieniem rozkazów (błąd nasłuchu).
class ScriptedSpecialOrderService extends SpecialOrderSyncService {
  ScriptedSpecialOrderService(FakeFirebaseFirestore firestore) : super(firestore: firestore);

  /// Gdy ustawione — zastępuje potwierdzenie; `real` wykonuje prawdziwy zapis.
  Future<void> Function(Future<void> Function() real)? onAcknowledge;

  /// Gdy ustawione — zastępuje strumień rozkazów adresata.
  Stream<List<SpecialOrder>> Function(String uid)? onWatch;

  int acknowledgeCalls = 0;
  int watchCalls = 0;

  @override
  Future<void> acknowledge(String id, {required String receiverName, required DateTime at}) {
    acknowledgeCalls++;
    Future<void> real() => super.acknowledge(id, receiverName: receiverName, at: at);
    final hook = onAcknowledge;
    return hook == null ? real() : hook(real);
  }

  @override
  Stream<List<SpecialOrder>> watchForRecipient(String uid) {
    watchCalls++;
    final hook = onWatch;
    return hook == null ? super.watchForRecipient(uid) : hook(uid);
  }
}
