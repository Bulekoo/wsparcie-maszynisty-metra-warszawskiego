import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';

import '../models/capability.dart';
import '../models/contact.dart';
import '../models/staff_position.dart';
import '../utils/password_policy.dart';
import '../utils/service_number_login.dart';

class ProvisionedAccount {
  final String serviceNumber;
  final String tempPassword;

  /// Stanowisko, z jakim konto faktycznie powstało — ekran pokazuje je
  /// razem z hasłem, żeby pomyłka w wyborze wyszła od razu, a nie dopiero
  /// gdy ktoś zobaczy za dużo albo za mało.
  final StaffPosition position;

  ProvisionedAccount({
    required this.serviceNumber,
    required this.tempPassword,
    this.position = StaffPosition.maszynista,
  });
}

/// Konto logowania w Firebase Auth powstało, profil `users/{uid}` nie, a
/// próba skasowania konta logowania też się nie udała. Takiego konta nie
/// da się ani założyć ponownie (email-already-in-use), ani naprawić z
/// aplikacji — administrator musi usunąć użytkownika w konsoli Firebase.
class OrphanedAuthAccountException implements Exception {
  final String serviceNumber;
  final Object cause;

  OrphanedAuthAccountException(this.serviceNumber, this.cause);

  @override
  String toString() =>
      'Konto logowania $serviceNumber powstało bez profilu i nie dało się go cofnąć: $cause';
}

/// Zakłada konta pracowników na podstawie spisu telefonów: administrator
/// dostaje tylko login (numer służbowy) i hasło tymczasowe do przekazania
/// tej osobie, a ona musi je zmienić przy pierwszym logowaniu (patrz
/// AuthGate + mustChangePassword).
///
/// Firebase Auth nie pozwala klientowi założyć konta "komuś innemu" bez
/// wylogowania siebie — `createUserWithEmailAndPassword` od razu loguje
/// wywołującego jako nowego użytkownika. Dlatego zakładanie konta robimy
/// na dodatkowej, pomocniczej instancji FirebaseApp, żeby sesja
/// administratora w głównej aplikacji w ogóle się nie zmieniła.
class AccountProvisioningService {
  AccountProvisioningService({
    FirebaseFirestore? firestore,
    Future<FirebaseAuth> Function()? secondaryAuth,
  })  : _firestoreOverride = firestore,
        _secondaryAuthOverride = secondaryAuth;

  // Leniwie, nie w polu — ekran tworzy serwis w inicjalizatorze pola, a
  // testy podstawiają atrapy bez inicjalizacji Firebase.
  final FirebaseFirestore? _firestoreOverride;
  final Future<FirebaseAuth> Function()? _secondaryAuthOverride;

  FirebaseFirestore get _firestore => _firestoreOverride ?? FirebaseFirestore.instance;

  static const _secondaryAppName = 'AccountProvisioning';
  static const _upper = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
  static const _lower = 'abcdefghijkmnopqrstuvwxyz';
  static const _digits = '23456789';
  static const _special = '!@#%&*?';

  Future<FirebaseApp> _secondaryApp() async {
    final existing = Firebase.apps.where((a) => a.name == _secondaryAppName);
    if (existing.isNotEmpty) return existing.first;
    return Firebase.initializeApp(name: _secondaryAppName, options: Firebase.app().options);
  }

  String generateTempPassword({int length = 10}) {
    final rand = Random.secure();
    final required = [
      _upper[rand.nextInt(_upper.length)],
      _lower[rand.nextInt(_lower.length)],
      _digits[rand.nextInt(_digits.length)],
      _special[rand.nextInt(_special.length)],
    ];
    const all = _upper + _lower + _digits + _special;
    final rest = List.generate(length - required.length, (_) => all[rand.nextInt(all.length)]);
    final chars = [...required, ...rest]..shuffle(rand);
    final password = chars.join();
    assert(PasswordPolicy.isValid(password));
    return password;
  }

  Future<FirebaseAuth> _resolveSecondaryAuth() async {
    if (_secondaryAuthOverride != null) return _secondaryAuthOverride();
    return FirebaseAuth.instanceFor(app: await _secondaryApp());
  }

  /// Trzy kroki (konto Auth, profil `users/{uid}`, wpis `login_lookup`) nie
  /// są jedną transakcją — Auth i Firestore to osobne usługi. Jeśli konto
  /// Auth już powstało, a zapis profilu padł (słaby zasięg w zajezdni,
  /// błąd reguł), zostawało konto logowania bez profilu: ponowne „Utwórz
  /// konto” kończyło się email-already-in-use, konta nie było na liście,
  /// a maszynista po zalogowaniu widział „usunięte przez administratora”.
  /// Dlatego profil i wpis logowania idą jednym batchem, a gdy batch padnie,
  /// kasujemy świeżo założone konto Auth (jesteśmy nim jeszcze zalogowani
  /// na pomocniczej instancji), żeby dało się spróbować jeszcze raz.
  ///
  /// [position] — stanowisko nowego konta. Spis telefonów nie mówi, kto jest
  /// kim, więc wybiera je administrator dla zakładanej partii; domyślnie
  /// maszynista (najmniej uprawnień). Nowe konto nigdy nie powstaje jako
  /// administrator aplikacji ani z uprawnieniami nadanymi indywidualnie —
  /// to świadoma decyzja podejmowana osobno, w edycji konta.
  Future<ProvisionedAccount> createAccountForContact(
    Contact contact, {
    StaffPosition position = StaffPosition.maszynista,
  }) async {
    final secondaryAuth = await _resolveSecondaryAuth();
    final password = generateTempPassword();
    final email = pseudoEmailForServiceNumber(contact.evidenceNumber);

    final credential =
        await secondaryAuth.createUserWithEmailAndPassword(email: email, password: password);
    final user = credential.user!;
    try {
      final batch = _firestore.batch();
      batch.set(_firestore.collection('users').doc(user.uid), {
        'email': email,
        // Komplet pól dostępu (stanowisko, isAdmin, nadane uprawnienia oraz
        // dawne role/canUseBreakPlanner/isBetaTester dla starszych wersji
        // aplikacji) — ten sam kształt, jaki zapisuje edycja konta, żeby
        // świeże konto nie różniło się od edytowanego.
        ...UserAccess(position: position).toUserData(),
        'approved': true,
        'mustChangePassword': true,
        'firstName': contact.firstName,
        'lastName': contact.lastName,
        'serviceNumber': contact.evidenceNumber,
        'licenseNumber': contact.driverNumber ?? '',
        'licenseStatus': contact.driverNumber == null ? (contact.driverStatus ?? '') : '',
        'phoneNumber': contact.mobile,
        'secondaryPhone': contact.secondaryPhone ?? '',
        'createdAt': FieldValue.serverTimestamp(),
      });
      // Pozwala ekranowi logowania zamienić numer służbowy na e-mail konta bez
      // wcześniejszego zalogowania (patrz resolveLoginIdentifiers).
      batch.set(
        _firestore.collection('login_lookup').doc(contact.evidenceNumber),
        {'uid': user.uid, 'email': email},
      );
      await batch.commit();
    } catch (e) {
      try {
        await user.delete();
      } catch (deleteError) {
        throw OrphanedAuthAccountException(contact.evidenceNumber, deleteError);
      }
      rethrow;
    } finally {
      // Wylogowanie dopiero tutaj — do skasowania konta Auth potrzebna jest
      // jeszcze sesja tego użytkownika na pomocniczej instancji.
      await secondaryAuth.signOut();
    }

    return ProvisionedAccount(
      serviceNumber: contact.evidenceNumber,
      tempPassword: password,
      position: position,
    );
  }
}
