import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:maszynista_metra/providers/auth_provider.dart';
import 'package:maszynista_metra/services/auth_service.dart';

/// Pierwsze [failures] odczyty profilu padają jak `[cloud_firestore/unavailable]`
/// na web bez cache offline; kolejne przechodzą normalnie.
class _FlakyAuthService extends AuthService {
  int failures;

  _FlakyAuthService({required super.auth, required super.firestore, required this.failures});

  @override
  Future<AppUser?> loadCurrentAppUser() async {
    if (failures > 0) {
      failures--;
      throw Exception('[cloud_firestore/unavailable] The service is currently unavailable.');
    }
    return super.loadCurrentAppUser();
  }
}

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 10));

void main() {
  late FakeFirebaseFirestore firestore;
  late MockFirebaseAuth auth;

  setUp(() async {
    final mockUser = MockUser(uid: 'u1', email: 'jan@example.com');
    auth = MockFirebaseAuth(signedIn: true, mockUser: mockUser);
    firestore = FakeFirebaseFirestore();
    await firestore.collection('users').doc('u1').set({'email': 'jan@example.com', 'role': 'maszynista'});
  });

  test('F052: błąd odczytu profilu przy zapamiętanej sesji nie zostawia wiecznego spinnera', () async {
    final provider = AuthProvider(
      authService: _FlakyAuthService(auth: auth, firestore: firestore, failures: 1),
    );
    await _settle();

    expect(provider.status, AuthStatus.error, reason: 'loading bez końca = brak wyjścia dla użytkownika');
    expect(provider.errorMessage, contains('spróbuj ponownie'));
    expect(auth.currentUser, isNotNull, reason: 'sesja jest dobra — nie wylogowujemy za błąd sieci');
  });

  test('F052: „Ponów” po odzyskaniu sieci wpuszcza do aplikacji', () async {
    final provider = AuthProvider(
      authService: _FlakyAuthService(auth: auth, firestore: firestore, failures: 1),
    );
    await _settle();
    expect(provider.status, AuthStatus.error);

    await provider.retryLoad();

    expect(provider.status, AuthStatus.signedIn);
    expect(provider.appUser?.uid, 'u1');
    expect(provider.errorMessage, isNull);
  });

  test('F052: ponowienie bez sieci zostaje w stanie błędu, nie w loading', () async {
    final provider = AuthProvider(
      authService: _FlakyAuthService(auth: auth, firestore: firestore, failures: 2),
    );
    await _settle();

    await provider.retryLoad();

    expect(provider.status, AuthStatus.error);
  });
}
