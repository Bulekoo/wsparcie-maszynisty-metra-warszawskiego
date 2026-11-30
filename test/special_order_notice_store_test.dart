import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/providers/special_order_provider.dart';
import 'package:maszynista_metra/services/special_order_sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'special_order_fixtures.dart';

/// Trwała pamięć „Rozumiem" (SharedPreferences) i provider złożony tak, jak
/// w aplikacji — z domyślnymi zależnościami.
void main() {
  const prefsKey = 'special_orders_dismissed_revocations_masz1';

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('PrefsSpecialOrderNoticeStore', () {
    test('nic nie zapisano: pusty zbiór', () async {
      expect(await PrefsSpecialOrderNoticeStore().loadDismissedRevocations('masz1'), isEmpty);
    });

    test('zapis jest trwały — czyta go także nowy obiekt (ponowne uruchomienie aplikacji)', () async {
      await PrefsSpecialOrderNoticeStore().saveDismissedRevocations('masz1', {'a', 'b'});

      expect(await PrefsSpecialOrderNoticeStore().loadDismissedRevocations('masz1'), {'a', 'b'});
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(prefsKey), unorderedEquals(['a', 'b']));
    });

    test('każde konto na urządzeniu ma własną pamięć', () async {
      final store = PrefsSpecialOrderNoticeStore();
      await store.saveDismissedRevocations('masz1', {'a'});
      await store.saveDismissedRevocations('masz2', {'b', 'c'});

      expect(await store.loadDismissedRevocations('masz1'), {'a'});
      expect(await store.loadDismissedRevocations('masz2'), {'b', 'c'});
      expect(await store.loadDismissedRevocations('masz3'), isEmpty);
    });

    test('kolejny zapis zastępuje poprzedni', () async {
      final store = PrefsSpecialOrderNoticeStore();
      await store.saveDismissedRevocations('masz1', {'a', 'b'});
      await store.saveDismissedRevocations('masz1', {'b'});
      expect(await store.loadDismissedRevocations('masz1'), {'b'});
    });
  });

  group('SpecialOrderProvider z domyślnymi zależnościami', () {
    test('SpecialOrderProvider() powstaje bez Firebase i niczego nie słucha, dopóki nie dostanie konta', () {
      final provider = SpecialOrderProvider();
      addTearDown(provider.dispose);

      expect(provider.isBound, isFalse);
      expect(provider.expectsOrders, isFalse);
      expect(provider.loading, isFalse);
      expect(provider.orders, isEmpty);
      expect(provider.pending, isEmpty);
      expect(provider.revocationNotices, isEmpty);
      expect(provider.streamError, isNull);
      expect(provider.fromCache, isFalse);
      expect(provider.offline, isFalse);
      expect(provider.takeEvents(), isEmpty);
      expect(provider.streamRetryDelay, const Duration(seconds: 10));
      expect(provider.offlineWarningDelay, const Duration(seconds: 20));
      // Bez konta nie ma czego wylogowywać ani ponawiać — i nic nie sięga
      // po FirebaseFirestore.instance.
      provider.unbind();
      provider.retry();
      provider.bindUser(null);
    });

    test('domyślna pamięć „Rozumiem" to SharedPreferences: zamknięte odwołanie nie wraca po restarcie', () async {
      final firestore = FakeFirebaseFirestore();
      final service = SpecialOrderSyncService(firestore: firestore);
      final id = await service.issue(testOrder());
      await service.revoke(id, byUid: 'dysp1', byName: 'Nowak', at: DateTime(2026, 11, 29, 15, 0));
      DateTime now() => DateTime(2026, 11, 29, 16, 0);

      final first = SpecialOrderProvider(service: service, now: now);
      first.bind('masz1', 'Jan Kowalski');
      await pumpEventQueue();
      expect(first.revocationNotices.map((o) => o.id), [id]);
      first.dismissRevocation(id);
      await pumpEventQueue();
      first.dispose();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(prefsKey), [id]);

      final second = SpecialOrderProvider(service: service, now: now);
      addTearDown(second.dispose);
      second.bind('masz1', 'Jan Kowalski');
      await pumpEventQueue();
      expect(second.revocationNotices, isEmpty);
      expect(second.takeEvents(), isEmpty);
    });

    test('pamięć „Rozumiem" jest przycinana do 200 ostatnich odwołań', () async {
      final provider = SpecialOrderProvider(
        service: SpecialOrderSyncService(firestore: FakeFirebaseFirestore()),
        now: () => DateTime(2026, 11, 29, 16, 0),
      );
      addTearDown(provider.dispose);
      provider.bind('masz1', 'Jan Kowalski');
      await pumpEventQueue();

      for (var i = 0; i < 205; i++) {
        provider.dismissRevocation('rozkaz-$i');
      }
      await pumpEventQueue();

      final saved = await PrefsSpecialOrderNoticeStore().loadDismissedRevocations('masz1');
      expect(saved, hasLength(200));
      expect(saved, isNot(contains('rozkaz-4')), reason: 'najstarsze wypadają');
      expect(saved, containsAll(['rozkaz-5', 'rozkaz-204']));
    });
  });
}
