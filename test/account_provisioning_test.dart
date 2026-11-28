import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:maszynista_metra/models/capability.dart';
import 'package:maszynista_metra/models/contact.dart';
import 'package:maszynista_metra/models/staff_position.dart';
import 'package:maszynista_metra/services/account_provisioning_service.dart';

/// MockUser.delete() nic nie robi — potrzebujemy wiedzieć, czy serwis w
/// ogóle próbował skasować świeżo założone konto Auth.
// ignore: must_be_immutable
class _TrackedUser extends MockUser {
  bool deleted = false;
  final Object? deleteError;

  _TrackedUser({required super.uid, required super.email, this.deleteError});

  @override
  Future<void> delete() async {
    if (deleteError != null) throw deleteError!;
    deleted = true;
  }
}

// firebase_auth_mocks nie eksportuje swojej klasy poświadczeń.
class _Credential implements UserCredential {
  @override
  final User user;

  _Credential(this.user);

  @override
  AdditionalUserInfo? get additionalUserInfo => null;

  @override
  AuthCredential? get credential => null;
}

class _TrackingAuth extends MockFirebaseAuth {
  _TrackedUser? created;
  final Object? deleteError;
  bool signedOut = false;

  _TrackingAuth({this.deleteError});

  @override
  Future<UserCredential> createUserWithEmailAndPassword({
    required String email,
    required String password,
  }) async {
    created = _TrackedUser(uid: 'new-uid', email: email, deleteError: deleteError);
    return _Credential(created!);
  }

  @override
  Future<void> signOut() async {
    signedOut = true;
  }
}

/// Reguły odrzucające zapis profilu — tak wygląda z perspektywy klienta
/// zarówno błąd reguł, jak i brak sieci w chwili zapisu.
const _denyUsersWrite = '''
rules_version = '2';
service cloud.firestore {
  match /databases/{database}/documents {
    match /users/{uid} {
      allow read: if true;
      allow write: if false;
    }
    match /login_lookup/{id} {
      allow read, write: if true;
    }
  }
}
''';

final _contact = Contact(
  lastName: 'Kowalski',
  firstName: 'Jan',
  evidenceNumber: '1234',
  driverNumber: '111',
  mobile: '600100200',
);

void main() {
  test('ścieżka szczęśliwa: profil i wpis logowania powstają, sesja pomocnicza jest wylogowana', () async {
    final firestore = FakeFirebaseFirestore();
    final auth = _TrackingAuth();
    final service = AccountProvisioningService(firestore: firestore, secondaryAuth: () async => auth);

    final account = await service.createAccountForContact(_contact);

    expect(account.serviceNumber, '1234');
    final user = await firestore.collection('users').doc('new-uid').get();
    expect(user.data()!['serviceNumber'], '1234');
    expect(user.data()!['mustChangePassword'], isTrue);
    final lookup = await firestore.collection('login_lookup').doc('1234').get();
    expect(lookup.data()!['email'], '1234@maszynista.local');
    expect(auth.created!.deleted, isFalse);
    expect(auth.signedOut, isTrue);
  });

  test('bez wyboru stanowiska konto powstaje jako maszynista — z kompletem pól dostępu, nowych i dawnych', () async {
    final firestore = FakeFirebaseFirestore();
    final service = AccountProvisioningService(firestore: firestore, secondaryAuth: () async => _TrackingAuth());

    final account = await service.createAccountForContact(_contact);

    expect(account.position, StaffPosition.maszynista);
    final data = (await firestore.collection('users').doc('new-uid').get()).data()!;
    expect(data['position'], 'maszynista');
    expect(data['isAdmin'], isFalse);
    expect(data['extraCapabilities'], isEmpty);
    // Dawne pola — starsze wersje aplikacji i reguły sprzed stanowisk.
    expect(data['role'], 'maszynista');
    expect(data['canUseBreakPlanner'], isFalse);
    expect(data['isBetaTester'], isFalse);
    expect(UserAccess.fromUserData(data).effective, {Capability.drive});
  });

  test('konto zakładane z wybranym stanowiskiem dostaje to stanowisko i nic ponad nie', () async {
    for (final position in StaffPosition.values) {
      final firestore = FakeFirebaseFirestore();
      final service = AccountProvisioningService(firestore: firestore, secondaryAuth: () async => _TrackingAuth());

      final account = await service.createAccountForContact(_contact, position: position);

      expect(account.position, position);
      final data = (await firestore.collection('users').doc('new-uid').get()).data()!;
      expect(data, containsPair('position', position.code));
      for (final entry in UserAccess(position: position).toUserData().entries) {
        expect(data[entry.key], entry.value, reason: '${position.code}: ${entry.key}');
      }
      final access = UserAccess.fromUserData(data);
      expect(access.position, position);
      expect(access.isAdmin, isFalse, reason: 'administratora nadaje się świadomie, w edycji konta');
      expect(access.extra, isEmpty);
      expect(access.effective, kPositionCapabilities[position], reason: position.code);
      // Reszta profilu jak dotąd.
      expect(data['serviceNumber'], '1234');
      expect(data['approved'], isTrue);
      expect(data['mustChangePassword'], isTrue);
    }
  });

  test('F045: gdy zapis profilu pada, świeże konto Auth jest kasowane — da się spróbować ponownie', () async {
    final firestore = FakeFirebaseFirestore(securityRules: _denyUsersWrite);
    final auth = _TrackingAuth();
    final service = AccountProvisioningService(firestore: firestore, secondaryAuth: () async => auth);

    await expectLater(service.createAccountForContact(_contact), throwsA(isNot(isA<OrphanedAuthAccountException>())));

    expect(auth.created!.deleted, isTrue, reason: 'bez tego kolejna próba kończy się email-already-in-use');
    expect(auth.signedOut, isTrue, reason: 'wylogowanie dopiero PO próbie skasowania konta');
    final lookup = await firestore.collection('login_lookup').doc('1234').get();
    expect(lookup.exists, isFalse, reason: 'wpis logowania bez profilu to martwy drogowskaz');
  });

  test('F045: gdy nie da się nawet cofnąć konta Auth, administrator dostaje o tym jasny sygnał', () async {
    final firestore = FakeFirebaseFirestore(securityRules: _denyUsersWrite);
    final auth = _TrackingAuth(deleteError: FirebaseAuthException(code: 'network-request-failed'));
    final service = AccountProvisioningService(firestore: firestore, secondaryAuth: () async => auth);

    await expectLater(
      service.createAccountForContact(_contact),
      throwsA(isA<OrphanedAuthAccountException>().having((e) => e.serviceNumber, 'serviceNumber', '1234')),
    );
    expect(auth.signedOut, isTrue);
  });
}
