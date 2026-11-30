import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/providers/special_order_provider.dart';
import 'package:maszynista_metra/services/special_order_sync_service.dart';
import 'package:maszynista_metra/widgets/incoming_special_order_gate.dart';
import 'package:maszynista_metra/widgets/root_back_guard.dart';

import 'special_order_fixtures.dart';

const _home = 'EKRAN GŁÓWNY';
const _clock = 'ZEGAR PUNKTUALNOŚCI';
const _fullScreenTitle = 'ROZKAZ DO POTWIERDZENIA';

/// Ten sam układ co w main.dart: RootBackGuard NAD MaterialApp, bramka
/// rozkazów w MaterialApp.builder, ten sam ValueNotifier w obu.
void main() {
  late FakeFirebaseFirestore firestore;
  late SpecialOrderSyncService service;
  late SpecialOrderProvider provider;
  late ValueNotifier<bool> covering;

  setUp(() {
    firestore = FakeFirebaseFirestore();
    service = SpecialOrderSyncService(firestore: firestore);
    provider = SpecialOrderProvider(
      service: service,
      // Tuż po wydaniu rozkazu testowego — świeży, więc staje na pełnym ekranie.
      now: () => DateTime(2026, 11, 29, 14, 6),
      noticeStore: MemorySpecialOrderNoticeStore(),
    );
    covering = ValueNotifier<bool>(false);
  });

  tearDown(() {
    provider.dispose();
    covering.dispose();
  });

  Future<void> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RootBackGuard(
        swallow: covering,
        child: MaterialApp(
          builder: (context, child) => IncomingSpecialOrderGate(
            provider: provider,
            alert: (_) {},
            covering: covering,
            armDelay: Duration.zero,
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Center(child: Text(_clock)))),
                  ),
                  child: const Text(_home),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    provider.bind('masz1', 'Jan Kowalski');
    await tester.pumpAndSettle();
    // Maszynista jest na zegarze punktualności (drugi ekran na stosie).
    await tester.tap(find.text(_home));
    await tester.pumpAndSettle();
    expect(find.text(_clock), findsOneWidget);
  }

  testWidgets('bez rozkazu „wstecz" działa normalnie — cofa z zegara na ekran główny', (tester) async {
    await pumpApp(tester);

    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text(_clock), findsNothing);
    expect(find.text(_home), findsOneWidget);
  });

  testWidgets('przy pełnoekranowym rozkazie „wstecz" jest połknięte — zegar pod rozkazem zostaje', (tester) async {
    await pumpApp(tester);
    final id = await service.issue(testOrder());
    await tester.pumpAndSettle();
    expect(find.text(_fullScreenTitle), findsOneWidget);
    expect(covering.value, isTrue);

    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    // Rozkaz dalej na ekranie, a pod nim nadal zegar (nie cofnięty po cichu).
    expect(find.text(_fullScreenTitle), findsOneWidget);
    expect(find.text(_clock, skipOffstage: false), findsOneWidget);

    // Rozkaz potwierdzony (stan z serwera) — pełny ekran znika, a „wstecz"
    // znów cofa nawigator.
    await service.acknowledge(id, receiverName: 'Jan Kowalski', at: DateTime(2026, 11, 29, 14, 7));
    await tester.pumpAndSettle();
    expect(find.text(_fullScreenTitle), findsNothing);
    expect(covering.value, isFalse);
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text(_clock), findsNothing);
    expect(find.text(_home), findsOneWidget);
  });
}
