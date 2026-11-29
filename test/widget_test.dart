import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:maszynista_metra/models/capability.dart';
import 'package:maszynista_metra/models/staff_position.dart';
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

/// Zalogowane konto z dokumentem `users/{uid}` o podanej treści — tą samą
/// drogą, którą aplikacja wczytuje prawdziwe konto (AuthService).
Future<AuthProvider> _signedInWithUserDoc(Map<String, dynamic> userDoc) async {
  final mockUser = MockUser(uid: 'test-uid', email: 'konto@example.com');
  final firestore = FakeFirebaseFirestore();
  await firestore.collection('users').doc(mockUser.uid).set({'email': mockUser.email, ...userDoc});
  return AuthProvider(
    authService: AuthService(
      auth: MockFirebaseAuth(signedIn: true, mockUser: mockUser),
      firestore: firestore,
    ),
  );
}

/// Konto o danym stanowisku/uprawnieniach. Dokument powstaje z
/// [UserAccess.toUserData], czyli zawiera też dawne pole `role` (zgrubny
/// „poziom" dla starszych wersji) — mistrz płacht ma tam `instruktor`. Jeśli
/// ekran główny zapytałby o dawną rolę zamiast o uprawnienie, testy niżej
/// to wyłapią.
Future<AuthProvider> _signedIn(UserAccess access) => _signedInWithUserDoc(access.toUserData());

/// Ekran tak wysoki, żeby siatka zbudowała WSZYSTKIE kafelki naraz — GridView
/// buduje leniwie, więc przy domyślnych 800×600 „nie znaleziono kafelka"
/// znaczyłoby tylko tyle, że jest poniżej krawędzi ekranu.
Future<void> _pumpHome(WidgetTester tester, AuthProvider authProvider) async {
  tester.view.physicalSize = const Size(1000, 3000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_wrap(authProvider));
  await tester.pumpAndSettle();
}

Set<String> _tileLabels(WidgetTester tester) => tester
    .widgetList<Text>(find.descendant(of: find.byType(GridView), matching: find.byType(Text)))
    .map((t) => t.data!)
    .toSet();

// Kafelki pogrupowane tak, jak ekran główny je bramkuje.
const _dlaKazdego = {
  'Rozkłady i trasy',
  'Sytuacja ruchowa',
  'Zgłoś usterkę',
  'Ograniczenia na linii',
  'Zamknięcia odcinków',
  'Geometria linii',
  'Książki pokładowe',
  'Spis telefonów',
  'Grafiki',
  'Egzamin okresowy',
  'Płachty',
};
// „Rozkazy szczególne" to rozkazy adresowane do prowadzącego pociąg.
const _jazda = {'Zegar punktualności', 'Rozkazy szczególne', 'Checklisty', 'Moje zmiany', 'Moje autoryzacje'};
const _wydawanieRozkazow = {'Wydawanie rozkazów'};
const _zgloszenia = {'Zgłoszenia maszynistów'};
const _autoryzacje = {'Autoryzacje'};
const _generatorPrzerw = {'Generator przerw'};
const _administrator = {'Przerwy', 'Panel administratora'};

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

  group('konta sprzed stanowisk (dokument tylko z dawnym polem role)', () {
    testWidgets('Zalogowany maszynista widzi ekran główny z kafelkami', (tester) async {
      final authProvider = await _signedInWithUserDoc({'role': 'maszynista'});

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
    });

    testWidgets('dawny maszynista ma dokładnie to, co miał: jazdę, bez zgłoszeń i generatora przerw', (tester) async {
      await _pumpHome(tester, await _signedInWithUserDoc({'role': 'maszynista'}));

      expect(_tileLabels(tester), {..._dlaKazdego, ..._jazda});
      expect(find.text('Rozpocznij służbę'), findsOneWidget);
    });

    testWidgets('Maszynista z canUseBreakPlanner widzi Generator przerw mimo zwykłej roli', (tester) async {
      await _pumpHome(tester, await _signedInWithUserDoc({'role': 'maszynista', 'canUseBreakPlanner': true}));

      expect(_tileLabels(tester), {..._dlaKazdego, ..._jazda, ..._generatorPrzerw});
    });

    testWidgets('dawny instruktor nie traci niczego: zgłoszenia, autoryzacje, generator przerw', (tester) async {
      await _pumpHome(tester, await _signedInWithUserDoc({'role': 'instruktor'}));

      expect(_tileLabels(tester), {..._dlaKazdego, ..._jazda, ..._zgloszenia, ..._autoryzacje, ..._generatorPrzerw});
      expect(find.text('Rozpocznij służbę'), findsOneWidget);
    });

    testWidgets('dawny administrator nie traci niczego i dalej ma panel administratora', (tester) async {
      await _pumpHome(tester, await _signedInWithUserDoc({'role': 'administrator'}));

      expect(_tileLabels(tester), {
        ..._dlaKazdego,
        ..._jazda,
        ..._zgloszenia,
        ..._autoryzacje,
        ..._generatorPrzerw,
        ..._administrator,
        ..._wydawanieRozkazow,
      });
      expect(find.text('Rozpocznij służbę'), findsOneWidget);
    });
  });

  group('kafelki ekranu głównego wg uprawnień stanowiska', () {
    testWidgets('maszynista: jazda i to, co dla każdego', (tester) async {
      await _pumpHome(tester, await _signedIn(const UserAccess(position: StaffPosition.maszynista)));

      expect(_tileLabels(tester), {..._dlaKazdego, ..._jazda});
      expect(find.text('Rozpocznij służbę'), findsOneWidget);
      expect(find.text('Maszynista'), findsOneWidget);
    });

    testWidgets('instruktor: dodatkowo zgłoszenia, autoryzacje i generator przerw', (tester) async {
      await _pumpHome(tester, await _signedIn(const UserAccess(position: StaffPosition.instruktor)));

      expect(_tileLabels(tester), {..._dlaKazdego, ..._jazda, ..._zgloszenia, ..._autoryzacje, ..._generatorPrzerw});
      expect(find.text('Rozpocznij służbę'), findsOneWidget);
    });

    testWidgets('mistrz płacht: jazda i generator przerw, ale bez zgłoszeń i cudzych autoryzacji', (tester) async {
      // Dawne pole `role` ma u niego wartość `instruktor` (zgodność ze
      // starszymi wersjami) — a mimo to nie może dostać kafelków instruktora.
      await _pumpHome(tester, await _signedIn(const UserAccess(position: StaffPosition.mistrzPlacht)));

      expect(_tileLabels(tester), {..._dlaKazdego, ..._jazda, ..._generatorPrzerw});
      expect(find.text('Rozpocznij służbę'), findsOneWidget);
      expect(find.text('Mistrz Płacht'), findsOneWidget);
    });

    testWidgets('inspektor: zgłoszenia tak, zarządzanie autoryzacjami nie', (tester) async {
      await _pumpHome(tester, await _signedIn(const UserAccess(position: StaffPosition.inspektor)));

      expect(_tileLabels(tester), {..._dlaKazdego, ..._jazda, ..._zgloszenia});
    });

    testWidgets('dyspozytor metra: sensowny ekran bez kafelków jazdy i bez rozpoczynania służby', (tester) async {
      await _pumpHome(tester, await _signedIn(const UserAccess(position: StaffPosition.dyspozytorMetra)));

      // Wydawanie rozkazów szczególnych to jego narzędzie; własnych rozkazów
      // („Rozkazy szczególne") nie ma, bo nie prowadzi pociągu.
      expect(_tileLabels(tester), {..._dlaKazdego, ..._wydawanieRozkazow});
      expect(find.text('Rozpocznij służbę'), findsNothing);
      expect(find.text('Dyspozytor Metra'), findsOneWidget);
    });

    testWidgets('warsztatowiec: sensowny ekran bez kafelków jazdy i bez rozpoczynania służby', (tester) async {
      await _pumpHome(tester, await _signedIn(const UserAccess(position: StaffPosition.warsztatowiec)));

      expect(_tileLabels(tester), _dlaKazdego);
      expect(_tileLabels(tester), containsAll(['Książki pokładowe', 'Sytuacja ruchowa', 'Płachty', 'Spis telefonów']));
      expect(find.text('Rozpocznij służbę'), findsNothing);
    });

    testWidgets('administrator aplikacji: wszystko, niezależnie od stanowiska', (tester) async {
      await _pumpHome(
        tester,
        await _signedIn(const UserAccess(position: StaffPosition.warsztatowiec, isAdmin: true)),
      );

      expect(_tileLabels(tester), {
        ..._dlaKazdego,
        ..._jazda,
        ..._zgloszenia,
        ..._autoryzacje,
        ..._generatorPrzerw,
        ..._administrator,
        ..._wydawanieRozkazow,
      });
      expect(find.text('Rozpocznij służbę'), findsOneWidget);
      // W nagłówku stanowisko, a flaga administratora jako dopisek obok —
      // nie zamiast stanowiska.
      expect(find.text('Warsztatowiec · administrator'), findsOneWidget);
    });

    testWidgets('uprawnienie nadane indywidualnie dokłada kafelek ponad stanowisko', (tester) async {
      await _pumpHome(
        tester,
        await _signedIn(
          const UserAccess(position: StaffPosition.dyspozytorMetra, extra: {Capability.useBreakPlanner}),
        ),
      );

      expect(_tileLabels(tester), {..._dlaKazdego, ..._wydawanieRozkazow, ..._generatorPrzerw});
    });

    testWidgets('wydawanie rozkazów nadane indywidualnie (np. dyżurny stacji) dokłada kafelek maszyniście', (tester) async {
      await _pumpHome(
        tester,
        await _signedIn(
          const UserAccess(position: StaffPosition.maszynista, extra: {Capability.issueSpecialOrders}),
        ),
      );

      expect(_tileLabels(tester), {..._dlaKazdego, ..._jazda, ..._wydawanieRozkazow});
    });
  });
}
