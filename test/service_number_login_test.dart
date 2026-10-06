import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:maszynista_metra/services/auth_service.dart';
import 'package:maszynista_metra/utils/service_number_login.dart';

void main() {
  group('loginCandidatesFromLookup', () {
    test('bez wpisu — tylko domyślny pseudo-adres', () {
      expect(loginCandidatesFromLookup('4711', null), ['4711@maszynista.local']);
    });

    test('F071: pendingEmail jest drugim kandydatem, bo po kliknięciu linku Firebase zna już tylko jego', () {
      final candidates = loginCandidatesFromLookup('4711', {
        'uid': 'u1',
        'email': '4711@maszynista.local',
        'pendingEmail': 'jan@example.com',
      });
      expect(candidates, ['4711@maszynista.local', 'jan@example.com']);
    });

    test('po naprawieniu wpisu ten sam adres nie jest próbowany dwa razy', () {
      final candidates = loginCandidatesFromLookup('4711', {
        'email': 'jan@example.com',
        'pendingEmail': 'jan@example.com',
      });
      expect(candidates, ['jan@example.com']);
    });
  });

  group('resolveLoginIdentifiers', () {
    test('prawdziwy e-mail zostaje bez zmian, bez pytania bazy', () async {
      expect(await resolveLoginIdentifiers(' jan@example.com ', firestore: FakeFirebaseFirestore()),
          ['jan@example.com']);
    });

    test('numer służbowy czyta login_lookup razem z pendingEmail', () async {
      final firestore = FakeFirebaseFirestore();
      await firestore.collection('login_lookup').doc('4711').set({
        'uid': 'u1',
        'email': '4711@maszynista.local',
        'pendingEmail': 'jan@example.com',
      });
      expect(await resolveLoginIdentifiers('4711', firestore: firestore),
          ['4711@maszynista.local', 'jan@example.com']);
    });
  });

  group('signInFirstMatching', () {
    test('F071: po user-not-found na pseudo-adresie próbuje prawdziwego e-maila', () async {
      final attempted = <String>[];
      final result = await signInFirstMatching(['4711@maszynista.local', 'jan@example.com'], (id) async {
        attempted.add(id);
        if (id.endsWith('@maszynista.local')) {
          throw FirebaseAuthException(code: 'user-not-found');
        }
        return 'ok:$id';
      });
      expect(result, 'ok:jan@example.com');
      expect(attempted, ['4711@maszynista.local', 'jan@example.com']);
    });

    test('invalid-credential (złe hasło albo zły adres — Firebase nie rozróżnia) też przechodzi dalej', () async {
      final result = await signInFirstMatching(['a@x.pl', 'b@x.pl'], (id) async {
        if (id == 'a@x.pl') throw FirebaseAuthException(code: 'invalid-credential');
        return id;
      });
      expect(result, 'b@x.pl');
    });

    test('gdy wszyscy kandydaci odpadną, rzuca błąd ostatniej próby', () async {
      await expectLater(
        signInFirstMatching(['a@x.pl', 'b@x.pl'], (id) async {
          throw FirebaseAuthException(code: id == 'a@x.pl' ? 'user-not-found' : 'wrong-password');
        }),
        throwsA(isA<FirebaseAuthException>().having((e) => e.code, 'code', 'wrong-password')),
      );
    });

    test('błąd sieci przerywa od razu — nie dotyczy konkretnego adresu', () async {
      var attempts = 0;
      await expectLater(
        signInFirstMatching(['a@x.pl', 'b@x.pl'], (id) async {
          attempts++;
          throw FirebaseAuthException(code: 'network-request-failed');
        }),
        throwsA(isA<FirebaseAuthException>().having((e) => e.code, 'code', 'network-request-failed')),
      );
      expect(attempts, 1);
    });
  });

  group('AuthService', () {
    test('F071: addRecoveryEmail od razu dopisuje pendingEmail do login_lookup', () async {
      final mockUser = MockUser(uid: 'u1', email: '4711@maszynista.local');
      final firestore = FakeFirebaseFirestore();
      await firestore.collection('users').doc('u1').set({
        'email': '4711@maszynista.local',
        'role': 'maszynista',
        'serviceNumber': '4711',
      });
      await firestore.collection('login_lookup').doc('4711').set({
        'uid': 'u1',
        'email': '4711@maszynista.local',
      });
      final service = AuthService(
        auth: MockFirebaseAuth(signedIn: true, mockUser: mockUser),
        firestore: firestore,
      );

      final appUser = await service.addRecoveryEmail('jan@example.com');

      expect(appUser.recoveryEmail, 'jan@example.com');
      final lookup = await firestore.collection('login_lookup').doc('4711').get();
      expect(lookup.data()!['pendingEmail'], 'jan@example.com');
      expect(lookup.data()!['email'], '4711@maszynista.local',
          reason: 'do kliknięcia linku konto Auth nadal zna tylko pseudo-adres');
    });

    test('po potwierdzeniu e-maila wpis dostaje nowy adres, a pendingEmail znika', () async {
      final mockUser = MockUser(uid: 'u1', email: 'jan@example.com');
      final firestore = FakeFirebaseFirestore();
      await firestore.collection('users').doc('u1').set({
        'email': '4711@maszynista.local',
        'role': 'maszynista',
        'serviceNumber': '4711',
        'recoveryEmail': 'jan@example.com',
      });
      await firestore.collection('login_lookup').doc('4711').set({
        'uid': 'u1',
        'email': '4711@maszynista.local',
        'pendingEmail': 'jan@example.com',
      });
      final service = AuthService(
        auth: MockFirebaseAuth(signedIn: true, mockUser: mockUser),
        firestore: firestore,
      );

      await service.loadCurrentAppUser();
      // Zapis wpisu jest celowo bez await (patrz _loadAppUser) — dajemy mu
      // się dokończyć.
      await Future<void>.delayed(Duration.zero);

      final lookup = await firestore.collection('login_lookup').doc('4711').get();
      expect(lookup.data()!['email'], 'jan@example.com');
      expect(lookup.data()!.containsKey('pendingEmail'), isFalse);
    });
  });
}
