import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:maszynista_metra/models/capability.dart';
import 'package:maszynista_metra/models/staff_position.dart';
import 'package:maszynista_metra/screens/admin_user_edit_screen.dart';

Map<Capability, CapabilitySource> _sources({
  required StaffPosition position,
  bool isAdmin = false,
  Set<Capability> extra = const {},
}) => {
      for (final row in capabilityRows(position: position, isAdmin: isAdmin, extra: extra))
        row.capability: row.source,
    };

void main() {
  group('capabilityRows — co jest ze stanowiska, a co dodatkowo', () {
    test('zawsze jeden wiersz na każde uprawnienie, w kolejności enuma', () {
      for (final position in StaffPosition.values) {
        for (final admin in [false, true]) {
          final rows = capabilityRows(position: position, isAdmin: admin, extra: const {});
          expect(rows.map((r) => r.capability).toList(), Capability.values, reason: position.code);
        }
      }
    });

    test('uprawnienia z tabeli stanowiska są „ze stanowiska” i nieedytowalne; reszty konto nie ma', () {
      for (final position in StaffPosition.values) {
        final fromPosition = kPositionCapabilities[position]!;
        for (final row in capabilityRows(position: position, isAdmin: false, extra: const {})) {
          final reason = '${position.code}: ${row.capability.code}';
          if (fromPosition.contains(row.capability)) {
            expect(row.source, CapabilitySource.position, reason: reason);
            expect(row.granted, isTrue, reason: reason);
            expect(row.editable, isFalse, reason: reason);
          } else {
            expect(row.source, CapabilitySource.none, reason: reason);
            expect(row.granted, isFalse, reason: reason);
            expect(row.editable, isTrue, reason: reason);
          }
        }
      }
    });

    test('nadane dodatkowo jest posiadane i nadal przełączalne', () {
      final sources = _sources(
        position: StaffPosition.maszynista,
        extra: {Capability.useBreakPlanner, Capability.experimental},
      );
      expect(sources[Capability.drive], CapabilitySource.position);
      expect(sources[Capability.useBreakPlanner], CapabilitySource.extra);
      expect(sources[Capability.experimental], CapabilitySource.extra);
      expect(sources[Capability.editDutyRoster], CapabilitySource.none);

      final row = capabilityRows(
        position: StaffPosition.maszynista,
        isAdmin: false,
        extra: {Capability.useBreakPlanner},
      ).singleWhere((r) => r.capability == Capability.useBreakPlanner);
      expect(row.granted, isTrue);
      expect(row.editable, isTrue);
    });

    test('nadanie, które daje też stanowisko, pokazuje się jako „ze stanowiska”', () {
      final sources = _sources(position: StaffPosition.mistrzPlacht, extra: {Capability.useBreakPlanner});
      expect(sources[Capability.useBreakPlanner], CapabilitySource.position);
    });

    test('administrator ma wszystko: nic nie jest przełączalne, ale widać, co daje samo stanowisko', () {
      final rows = capabilityRows(
        position: StaffPosition.mistrzGrafikow,
        isAdmin: true,
        extra: {Capability.experimental},
      );
      for (final row in rows) {
        expect(row.granted, isTrue, reason: row.capability.code);
        expect(row.editable, isFalse, reason: row.capability.code);
      }
      final sources = {for (final r in rows) r.capability: r.source};
      expect(sources[Capability.drive], CapabilitySource.position);
      expect(sources[Capability.editMonthlySchedule], CapabilitySource.position);
      expect(sources[Capability.editDutyRoster], CapabilitySource.admin);
      expect(sources[Capability.experimental], CapabilitySource.admin);
    });

    test('wiersze zgadzają się z UserAccess.can dla każdej kombinacji', () {
      for (final position in StaffPosition.values) {
        for (final admin in [false, true]) {
          for (final extra in [<Capability>{}, {Capability.experimental, Capability.manageTraffic}]) {
            final access = UserAccess(position: position, isAdmin: admin, extra: extra);
            for (final row in capabilityRows(position: position, isAdmin: admin, extra: extra)) {
              expect(row.granted, access.can(row.capability), reason: '${position.code}/$admin/${row.capability.code}');
            }
          }
        }
      }
    });
  });

  group('resolveEditedAccess — co trafia do zapisu', () {
    const admin = UserAccess(position: StaffPosition.instruktor, isAdmin: true);
    const driver = UserAccess();

    test('administrator nie odbierze flagi SAMEMU SOBIE, nawet gdy ekran poda isAdmin: false', () {
      expect(isAdminSwitchLocked(original: admin, isOwnAccount: true), isTrue);
      final saved = resolveEditedAccess(
        original: admin,
        isOwnAccount: true,
        position: StaffPosition.maszynista,
        isAdmin: false,
        extra: const {},
      );
      expect(saved.isAdmin, isTrue);
      expect(saved.position, StaffPosition.maszynista, reason: 'własne stanowisko wolno zmienić');
    });

    test('innemu administratorowi flagę można odebrać', () {
      expect(isAdminSwitchLocked(original: admin, isOwnAccount: false), isFalse);
      final saved = resolveEditedAccess(
        original: admin,
        isOwnAccount: false,
        position: StaffPosition.instruktor,
        isAdmin: false,
        extra: const {},
      );
      expect(saved.isAdmin, isFalse);
    });

    test('blokada dotyczy tylko odbierania: flagę można nadać, a własne konto bez niej jej nie dostaje samo', () {
      expect(isAdminSwitchLocked(original: driver, isOwnAccount: true), isFalse);
      expect(isAdminSwitchLocked(original: driver, isOwnAccount: false), isFalse);
      expect(
        resolveEditedAccess(
          original: driver,
          isOwnAccount: false,
          position: StaffPosition.maszynista,
          isAdmin: true,
          extra: const {},
        ).isAdmin,
        isTrue,
      );
      expect(
        resolveEditedAccess(
          original: driver,
          isOwnAccount: true,
          position: StaffPosition.maszynista,
          isAdmin: false,
          extra: const {},
        ).isAdmin,
        isFalse,
      );
    });

    test('do extra trafia tylko to, czego nie daje stanowisko', () {
      final saved = resolveEditedAccess(
        original: driver,
        isOwnAccount: false,
        position: StaffPosition.mistrzPlacht,
        isAdmin: false,
        extra: {Capability.useBreakPlanner, Capability.drive, Capability.experimental},
      );
      expect(saved.extra, {Capability.experimental});
      expect(saved.toUserData()['extraCapabilities'], ['experimental']);
      // Efektywnie nic nie ubyło — to samo, tylko z właściwego źródła.
      expect(saved.effective, {
        Capability.drive,
        Capability.editDutyRoster,
        Capability.useBreakPlanner,
        Capability.experimental,
      });
    });

    test('nadania indywidualne zostają przy administratorze — wracają po odebraniu flagi', () {
      final saved = resolveEditedAccess(
        original: driver,
        isOwnAccount: false,
        position: StaffPosition.warsztatowiec,
        isAdmin: true,
        extra: {Capability.manageTraffic},
      );
      expect(saved.isAdmin, isTrue);
      expect(saved.extra, {Capability.manageTraffic});
    });

    test('dla każdego stanowiska zapis bez nadań daje dokładnie uprawnienia stanowiska', () {
      for (final position in StaffPosition.values) {
        final saved = resolveEditedAccess(
          original: driver,
          isOwnAccount: false,
          position: position,
          isAdmin: false,
          extra: const {},
        );
        expect(saved.effective, kPositionCapabilities[position], reason: position.code);
      }
    });
  });

  group('AccessEditor', () {
    Future<void> pump(
      WidgetTester tester, {
      StaffPosition position = StaffPosition.maszynista,
      bool isAdmin = false,
      Set<Capability> extra = const {},
      bool adminLocked = false,
      double width = 800,
      ValueChanged<StaffPosition>? onPositionChanged,
      ValueChanged<bool>? onAdminChanged,
      void Function(Capability, bool)? onExtraChanged,
    }) async {
      // Wysoki ekran — cała lista uprawnień naraz, bez przewijania w teście.
      tester.view.physicalSize = Size(width, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: AccessEditor(
                position: position,
                isAdmin: isAdmin,
                extra: extra,
                adminLocked: adminLocked,
                onPositionChanged: onPositionChanged ?? (_) {},
                onAdminChanged: onAdminChanged ?? (_) {},
                onExtraChanged: onExtraChanged ?? (_, _) {},
              ),
            ),
          ),
        ),
      );
    }

    Finder rowOf(Capability c) => find.byKey(ValueKey('capability-${c.code}'));

    SwitchListTile adminSwitch(WidgetTester tester) =>
        tester.widget<SwitchListTile>(find.byKey(const ValueKey('admin-switch')));

    testWidgets('pokazuje każde uprawnienie z etykietą i opisem', (tester) async {
      await pump(tester);
      for (final c in Capability.values) {
        expect(find.descendant(of: rowOf(c), matching: find.text(c.label)), findsOneWidget, reason: c.code);
        expect(find.descendant(of: rowOf(c), matching: find.text(c.description)), findsOneWidget, reason: c.code);
      }
    });

    testWidgets('mieści się na wąskim telefonie — także z komunikatem o blokadzie', (tester) async {
      // Przepełnienie układu zgłasza się w teście jako wyjątek.
      await pump(tester, width: 320, position: StaffPosition.zastepcaKierownika, isAdmin: true, adminLocked: true);
      expect(tester.takeException(), isNull);
      await pump(tester, width: 320, position: StaffPosition.dyspozytorElektrowozowni, extra: {Capability.experimental});
      expect(tester.takeException(), isNull);
    });

    testWidgets('uprawnienie ze stanowiska: zaznaczone, bez przełącznika, z dopiskiem „ze stanowiska”', (tester) async {
      await pump(tester, position: StaffPosition.mistrzPlacht);

      for (final c in kPositionCapabilities[StaffPosition.mistrzPlacht]!) {
        expect(find.descendant(of: rowOf(c), matching: find.byType(Switch)), findsNothing, reason: c.code);
        expect(find.descendant(of: rowOf(c), matching: find.byIcon(Icons.check_circle)), findsOneWidget);
        expect(
          find.descendant(of: rowOf(c), matching: find.text('ze stanowiska: Mistrz Płacht')),
          findsOneWidget,
          reason: c.code,
        );
      }
      final other = rowOf(Capability.manageTraffic);
      expect(find.descendant(of: other, matching: find.byType(Switch)), findsOneWidget);
      expect(find.descendant(of: other, matching: find.text('nadaj dodatkowo')), findsOneWidget);
      expect(tester.widget<SwitchListTile>(other).value, isFalse);
    });

    testWidgets('przełącznik „nadaj dodatkowo” zgłasza nadanie i odebranie', (tester) async {
      final changes = <(Capability, bool)>[];
      await pump(
        tester,
        extra: {Capability.experimental},
        onExtraChanged: (c, v) => changes.add((c, v)),
      );
      expect(find.descendant(of: rowOf(Capability.experimental), matching: find.text('nadane dodatkowo')), findsOneWidget);

      await tester.tap(rowOf(Capability.useBreakPlanner));
      await tester.tap(rowOf(Capability.experimental));

      expect(changes, [(Capability.useBreakPlanner, true), (Capability.experimental, false)]);
    });

    testWidgets('przy administratorze wszystkie uprawnienia są posiadane i żadnego nie da się przełączyć', (tester) async {
      await pump(tester, position: StaffPosition.warsztatowiec, isAdmin: true);

      for (final c in Capability.values) {
        expect(find.descendant(of: rowOf(c), matching: find.byIcon(Icons.check_circle)), findsOneWidget, reason: c.code);
        expect(find.descendant(of: rowOf(c), matching: find.byType(Switch)), findsNothing, reason: c.code);
      }
      expect(
        find.descendant(of: rowOf(Capability.manageRollingStock), matching: find.text('ze stanowiska: Warsztatowiec')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: rowOf(Capability.drive), matching: find.text('ma jako administrator aplikacji')),
        findsOneWidget,
      );
    });

    testWidgets('własne konto administratora: przełącznik zablokowany i jest napisane dlaczego', (tester) async {
      var changed = false;
      await pump(tester, isAdmin: true, adminLocked: true, onAdminChanged: (_) => changed = true);

      expect(adminSwitch(tester).value, isTrue);
      expect(adminSwitch(tester).onChanged, isNull);
      expect(find.textContaining('nie możesz sam sobie odebrać uprawnień'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('admin-switch')));
      await tester.pump();
      expect(changed, isFalse);
    });

    testWidgets('cudze konto: przełącznik administratora działa i nie ma komunikatu o blokadzie', (tester) async {
      bool? value;
      await pump(tester, onAdminChanged: (v) => value = v);

      expect(find.textContaining('nie możesz sam sobie odebrać uprawnień'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('admin-switch')));
      expect(value, isTrue);
    });

    testWidgets('lista stanowisk: 12 pozycji pod nagłówkami grup, wybór zgłasza stanowisko', (tester) async {
      StaffPosition? picked;
      await pump(tester, onPositionChanged: (p) => picked = p);

      await tester.tap(find.byType(DropdownButtonFormField<StaffPosition>));
      await tester.pumpAndSettle();

      for (final g in StaffGroup.values) {
        expect(find.text(g.label), findsWidgets, reason: g.label);
      }
      for (final p in StaffPosition.values) {
        expect(find.text(p.label), findsWidgets, reason: p.code);
      }

      // Nagłówek grupy niczego nie wybiera.
      await tester.tap(find.text(StaffGroup.warsztat.label).last);
      await tester.pumpAndSettle();
      expect(picked, isNull);

      await tester.tap(find.text(StaffPosition.dyspozytorMetra.label).last);
      await tester.pumpAndSettle();
      expect(picked, StaffPosition.dyspozytorMetra);
    });
  });
}
