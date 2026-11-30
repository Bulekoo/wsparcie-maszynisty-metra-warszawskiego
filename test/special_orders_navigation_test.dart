import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/providers/special_order_provider.dart';
import 'package:maszynista_metra/services/special_order_sync_service.dart';
import 'package:maszynista_metra/widgets/special_orders_hub.dart';

import 'special_order_fixtures.dart';

/// Zakładka „Rozkazy szczególne" w „Ograniczeniach na linii": kto co widzi.
void main() {
  late FakeFirebaseFirestore firestore;
  late SpecialOrderSyncService service;
  late SpecialOrderProvider provider;
  // Zegar tuż po wydaniu rozkazu testowego (29.11.2026 14:05) — rozkaz jest
  // świeży, a nie „zaległy sprzed wielu godzin".
  DateTime now() => DateTime(2026, 11, 29, 14, 6);

  setUp(() {
    firestore = FakeFirebaseFirestore();
    service = SpecialOrderSyncService(firestore: firestore);
    provider = SpecialOrderProvider(service: service, now: now, noticeStore: MemorySpecialOrderNoticeStore());
  });

  tearDown(() => provider.dispose());

  Future<void> pumpHub(WidgetTester tester, {required bool canIssue, required bool canDrive, bool withProvider = true}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: provider,
            builder: (context, _) =>
                SpecialOrdersHub(canIssue: canIssue, canDrive: canDrive, orders: withProvider ? provider : null),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> bindAndSettle(WidgetTester tester) async {
    provider.bind('masz1', 'Kowalski');
    await tester.pumpAndSettle();
  }

  const mine = ValueKey('special-orders-hub-mine');
  const board = ValueKey('special-orders-hub-board');
  const issue = ValueKey('special-orders-hub-issue');

  testWidgets('maszynista bez rozkazów: własne rozkazy, bez tablicy wydającego', (tester) async {
    await bindAndSettle(tester);
    await pumpHub(tester, canIssue: false, canDrive: true);

    expect(find.byKey(mine), findsOneWidget);
    expect(find.text('Nic nie czeka na potwierdzenie'), findsOneWidget);
    expect(find.byKey(board), findsNothing);
    expect(find.byKey(issue), findsNothing);
  });

  testWidgets('rozkaz czekający na potwierdzenie jest policzony słowem', (tester) async {
    await service.issue(testOrder());
    await bindAndSettle(tester);
    await pumpHub(tester, canIssue: false, canDrive: true);

    expect(find.text('Czeka na potwierdzenie: 1'), findsOneWidget);
    expect(find.byIcon(Icons.assignment_late), findsOneWidget);
  });

  testWidgets('dyspozytor: tablica i wydawanie, bez „moich rozkazów"', (tester) async {
    provider.bind('dysp1', 'Nowak');
    await tester.pumpAndSettle();
    await pumpHub(tester, canIssue: true, canDrive: false);

    expect(find.byKey(board), findsOneWidget);
    expect(find.byKey(issue), findsOneWidget);
    expect(find.byKey(mine), findsNothing);
    // Cel dotyku przycisku wydawania — wygodny jedną ręką.
    expect(tester.getSize(find.byKey(issue)).height, greaterThanOrEqualTo(48));
  });

  testWidgets('konto bez jazdy, które dostało rozkaz, ma do niego dojście', (tester) async {
    await service.issue(testOrder());
    await bindAndSettle(tester);
    await pumpHub(tester, canIssue: false, canDrive: false);

    expect(find.byKey(mine), findsOneWidget);
    expect(find.text('Czeka na potwierdzenie: 1'), findsOneWidget);
  });

  testWidgets('konto bez jazdy, bez wydawania i bez rozkazów widzi wyjaśnienie, nie pustą stronę', (tester) async {
    provider.bind('warsztat1', 'Wiśniewski');
    await tester.pumpAndSettle();
    await pumpHub(tester, canIssue: false, canDrive: false);

    expect(find.byKey(mine), findsNothing);
    expect(find.byKey(board), findsNothing);
    expect(find.textContaining('Na tym koncie nie ma rozkazów szczególnych'), findsOneWidget);
  });

  testWidgets('bez podpiętego nasłuchu rozkazów zakładka nie udaje, że rozkazów nie ma', (tester) async {
    await pumpHub(tester, canIssue: true, canDrive: true, withProvider: false);

    // Część „moje rozkazy" znika zamiast pokazywać „nic nie czeka".
    expect(find.byKey(mine), findsNothing);
    expect(find.text('Nic nie czeka na potwierdzenie'), findsNothing);
    expect(find.byKey(board), findsOneWidget);
  });
}
