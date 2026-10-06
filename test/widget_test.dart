import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:maszynista_metra/providers/auth_provider.dart';
import 'package:maszynista_metra/providers/checklist_provider.dart';
import 'package:maszynista_metra/providers/directory_provider.dart';
import 'package:maszynista_metra/providers/incident_provider.dart';
import 'package:maszynista_metra/providers/line_closure_provider.dart';
import 'package:maszynista_metra/providers/line_speed_restriction_provider.dart';
import 'package:maszynista_metra/providers/shift_provider.dart';
import 'package:maszynista_metra/screens/auth_gate.dart';
import 'package:maszynista_metra/services/auth_service.dart';

/// Komplet providerów, po które sięga HomeScreen — build() czyta
/// ShiftProvider, LineSpeedRestrictionProvider i LineClosureProvider, a
/// callbacki dodatkowo ChecklistProvider i DirectoryProvider. Gdy tej listy
/// nie uzupełniano razem z rozrostem ekranu, testy wywracały się na
/// ProviderNotFoundException, a nie na tym, co faktycznie sprawdzają.
Widget _wrap(AuthProvider authProvider) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AuthProvider>.value(value: authProvider),
      ChangeNotifierProvider(create: (_) => ShiftProvider()),
      ChangeNotifierProvider(create: (_) => LineSpeedRestrictionProvider()),
      ChangeNotifierProvider(create: (_) => LineClosureProvider()),
      ChangeNotifierProvider(create: (_) => ChecklistProvider()),
      ChangeNotifierProvider(create: (_) => DirectoryProvider()),
      ChangeNotifierProvider(create: (_) => IncidentProvider()),
    ],
    child: const MaterialApp(home: AuthGate()),
  );
}

void main() {
  testWidgets('Niezalogowany użytkownik widzi ekran logowania', (tester) async {
    final authProvider = AuthProvider(
      authService: AuthService(
        auth: MockFirebaseAuth(),
        firestore: FakeFirebaseFirestore(),
      ),
    );

    await tester.pumpWidget(_wrap(authProvider));
    await tester.pumpAndSettle();

    expect(find.text('Maszynista Metra'), findsOneWidget);
    expect(find.text('E-mail lub numer służbowy'), findsOneWidget);
    expect(find.text('Hasło'), findsOneWidget);
  });

  testWidgets('Zalogowany maszynista widzi ekran główny z kafelkami', (tester) async {
    final mockUser = MockUser(uid: 'test-uid', email: 'maszynista@example.com');
    final firestore = FakeFirebaseFirestore();
    await firestore.collection('users').doc('test-uid').set({
      'email': mockUser.email,
      'role': 'maszynista',
    });

    final authProvider = AuthProvider(
      authService: AuthService(
        auth: MockFirebaseAuth(signedIn: true, mockUser: mockUser),
        firestore: firestore,
      ),
    );

    await tester.pumpWidget(_wrap(authProvider));
    await tester.pumpAndSettle();

    expect(find.text('Zegar punktualności'), findsOneWidget);
    expect(find.text('Rozkłady i trasy'), findsOneWidget);
    expect(find.text('Sytuacja ruchowa'), findsOneWidget);
    expect(find.text('Zgłoś usterkę'), findsOneWidget);
    // Kafelek jest niżej w przewijalnej siatce.
    await tester.scrollUntilVisible(
      find.text('Checklisty'),
      200,
      scrollable: find.byType(Scrollable),
    );
    await tester.pumpAndSettle();
    expect(find.text('Checklisty'), findsOneWidget);
    // Maszynista nie widzi zakładki zgłoszeń instruktorskich.
    expect(find.text('Zgłoszenia maszynistów'), findsNothing);
    // Ani generatora przerw, dopóki administrator mu go indywidualnie nie włączy.
    expect(find.text('Generator przerw'), findsNothing);
  });

  testWidgets('Maszynista z canUseBreakPlanner widzi Generator przerw mimo zwykłej roli', (tester) async {
    final mockUser = MockUser(uid: 'flagged-uid', email: 'wybrany@example.com');
    final firestore = FakeFirebaseFirestore();
    await firestore.collection('users').doc('flagged-uid').set({
      'email': mockUser.email,
      'role': 'maszynista',
      'canUseBreakPlanner': true,
    });

    final authProvider = AuthProvider(
      authService: AuthService(
        auth: MockFirebaseAuth(signedIn: true, mockUser: mockUser),
        firestore: firestore,
      ),
    );

    await tester.pumpWidget(_wrap(authProvider));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Generator przerw'),
      200,
      scrollable: find.byType(Scrollable),
    );
    await tester.pumpAndSettle();

    expect(find.text('Generator przerw'), findsOneWidget);
  });

  testWidgets('Zalogowany instruktor widzi dodatkowy kafelek zgłoszeń', (tester) async {
    final mockUser = MockUser(uid: 'instr-uid', email: 'instruktor@example.com');
    final firestore = FakeFirebaseFirestore();
    await firestore.collection('users').doc('instr-uid').set({
      'email': mockUser.email,
      'role': 'instruktor',
    });

    final authProvider = AuthProvider(
      authService: AuthService(
        auth: MockFirebaseAuth(signedIn: true, mockUser: mockUser),
        firestore: firestore,
      ),
    );

    await tester.pumpWidget(_wrap(authProvider));
    await tester.pumpAndSettle();
    // Kafelek jest niżej w przewijalnej siatce.
    await tester.scrollUntilVisible(
      find.text('Zgłoszenia maszynistów'),
      200,
      scrollable: find.byType(Scrollable),
    );
    await tester.pumpAndSettle();

    expect(find.text('Zgłoszenia maszynistów'), findsOneWidget);
    // Instruktor ma dostęp do generatora przerw zawsze, bez osobnej flagi.
    expect(find.text('Generator przerw'), findsOneWidget);
  });
}
