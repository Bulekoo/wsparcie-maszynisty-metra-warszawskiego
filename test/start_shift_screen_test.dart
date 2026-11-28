import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:maszynista_metra/data/repositories/schedule_repository.dart';
import 'package:maszynista_metra/models/capability.dart';
import 'package:maszynista_metra/models/metro_line.dart';
import 'package:maszynista_metra/models/staff_position.dart';
import 'package:maszynista_metra/providers/auth_provider.dart';
import 'package:maszynista_metra/providers/checklist_provider.dart';
import 'package:maszynista_metra/providers/schedule_provider.dart';
import 'package:maszynista_metra/providers/shift_provider.dart';
import 'package:maszynista_metra/screens/start_shift_screen.dart';
import 'package:maszynista_metra/services/auth_service.dart';

/// Rozkład bez SQLite — ekranowi wystarczy jedna linia do wyboru.
class _FakeScheduleRepository extends ScheduleRepository {
  @override
  Future<List<MetroLine>> getLines() async => [MetroLine(id: 1, name: 'M1', colorHex: '#0000FF')];

  @override
  Future<Map<String, String>> getStationNames(int lineId) async => {};

  @override
  Future<List<ObiegSummary>> getObiegNumbers(int lineId, String dayType) async => [];
}

/// StartShiftScreen dla zalogowanego konta o podanym dokumencie
/// `users/{uid}` — wczytanego tą samą drogą co prawdziwe konto. Bez numeru
/// służbowego, więc ekran nie sięga po płachtę (Firestore).
Future<void> _pumpStartShift(WidgetTester tester, Map<String, dynamic> userDoc) async {
  final mockUser = MockUser(uid: 'test-uid', email: 'konto@example.com');
  final firestore = FakeFirebaseFirestore();
  await firestore.collection('users').doc(mockUser.uid).set({'email': mockUser.email, ...userDoc});
  final authProvider = AuthProvider(
    authService: AuthService(
      auth: MockFirebaseAuth(signedIn: true, mockUser: mockUser),
      firestore: firestore,
    ),
  );

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>.value(value: authProvider),
        ChangeNotifierProvider(create: (_) => ScheduleProvider(repository: _FakeScheduleRepository())),
        ChangeNotifierProvider(create: (_) => ShiftProvider()),
        ChangeNotifierProvider(create: (_) => ChecklistProvider()),
      ],
      child: MaterialApp(
        // Ekran dopiero po wczytaniu konta — tak jak w aplikacji (AuthGate).
        home: Consumer<AuthProvider>(
          builder: (_, auth, _) => auth.appUser == null ? const SizedBox.shrink() : const StartShiftScreen(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

final _roleDropdown = find.byType(DropdownButton<StaffPosition>);

/// Pozycje listy „Dzisiaj pełnię funkcję" w kolejności wyświetlania.
List<StaffPosition?> _roleItems(WidgetTester tester) =>
    tester.widget<DropdownButton<StaffPosition>>(_roleDropdown).items!.map((i) => i.value).toList();

StaffPosition? _selectedRole(WidgetTester tester) =>
    tester.widget<DropdownButton<StaffPosition>>(_roleDropdown).value;

Future<void> _pickRole(WidgetTester tester, StaffPosition role) async {
  await tester.tap(_roleDropdown);
  await tester.pumpAndSettle();
  await tester.tap(find.text(role.label).last);
  await tester.pumpAndSettle();
}

// Pola wypełniane tylko przy jeździe.
void _expectDrivingForm(Matcher matcher) {
  expect(find.text('Typ dnia'), matcher);
  expect(find.text('Obieg'), matcher);
  expect(find.text('Numer pociągu'), matcher);
}

void main() {
  testWidgets('maszynista nie wybiera „jako kto" — od razu formularz jazdy', (tester) async {
    await _pumpStartShift(tester, const UserAccess(position: StaffPosition.maszynista).toUserData());

    expect(_roleDropdown, findsNothing);
    _expectDrivingForm(findsOneWidget);
  });

  testWidgets('starszy maszynista nie wybiera „jako kto" — od razu formularz jazdy', (tester) async {
    await _pumpStartShift(tester, const UserAccess(position: StaffPosition.starszyMaszynista).toUserData());

    expect(_roleDropdown, findsNothing);
    _expectDrivingForm(findsOneWidget);
  });

  testWidgets('dawny instruktor: domyślnie swoja funkcja bez jazdy, po wyborze „Maszynista" — jazda', (tester) async {
    await _pumpStartShift(tester, {'role': 'instruktor'});

    expect(_roleItems(tester), [StaffPosition.instruktor, StaffPosition.maszynista]);
    expect(_selectedRole(tester), StaffPosition.instruktor);
    _expectDrivingForm(findsNothing);

    await _pickRole(tester, StaffPosition.maszynista);

    expect(_selectedRole(tester), StaffPosition.maszynista);
    _expectDrivingForm(findsOneWidget);
  });

  testWidgets('mistrz płacht: pełni swoją funkcję albo jedzie jako maszynista', (tester) async {
    await _pumpStartShift(tester, const UserAccess(position: StaffPosition.mistrzPlacht).toUserData());

    expect(_roleItems(tester), [StaffPosition.mistrzPlacht, StaffPosition.maszynista]);
    expect(_selectedRole(tester), StaffPosition.mistrzPlacht);
    _expectDrivingForm(findsNothing);

    await _pickRole(tester, StaffPosition.maszynista);

    _expectDrivingForm(findsOneWidget);
  });

  testWidgets('dawny administrator ma do wyboru jazdę i testową służbę „Instruktor" bez jazdy', (tester) async {
    await _pumpStartShift(tester, {'role': 'administrator'});

    expect(_roleItems(tester), [StaffPosition.maszynista, StaffPosition.instruktor]);
    expect(_selectedRole(tester), StaffPosition.maszynista);
    _expectDrivingForm(findsOneWidget);

    await _pickRole(tester, StaffPosition.instruktor);

    expect(_selectedRole(tester), StaffPosition.instruktor);
    _expectDrivingForm(findsNothing);
  });
}
