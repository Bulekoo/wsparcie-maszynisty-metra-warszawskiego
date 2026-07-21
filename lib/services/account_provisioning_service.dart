import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';

import '../models/contact.dart';
import '../models/user_role.dart';
import '../utils/password_policy.dart';
import '../utils/service_number_login.dart';

class ProvisionedAccount {
  final String serviceNumber;
  final String tempPassword;

  ProvisionedAccount({required this.serviceNumber, required this.tempPassword});
}

/// Zakłada konta maszynistów na podstawie spisu telefonów: administrator
/// dostaje tylko login (numer służbowy) i hasło tymczasowe do przekazania
/// kierowcy, a ten musi je zmienić przy pierwszym logowaniu (patrz
/// AuthGate + mustChangePassword).
///
/// Firebase Auth nie pozwala klientowi założyć konta "komuś innemu" bez
/// wylogowania siebie — `createUserWithEmailAndPassword` od razu loguje
/// wywołującego jako nowego użytkownika. Dlatego zakładanie konta robimy
/// na dodatkowej, pomocniczej instancji FirebaseApp, żeby sesja
/// administratora w głównej aplikacji w ogóle się nie zmieniła.
class AccountProvisioningService {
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

  Future<ProvisionedAccount> createAccountForContact(Contact contact) async {
    final app = await _secondaryApp();
    final secondaryAuth = FirebaseAuth.instanceFor(app: app);
    final password = generateTempPassword();
    final email = pseudoEmailForServiceNumber(contact.evidenceNumber);

    final credential =
        await secondaryAuth.createUserWithEmailAndPassword(email: email, password: password);
    final uid = credential.user!.uid;
    await secondaryAuth.signOut();

    await FirebaseFirestore.instance.collection('users').doc(uid).set({
      'email': email,
      'role': UserRole.maszynista.code,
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
    // wcześniejszego zalogowania (patrz resolveLoginIdentifier).
    await FirebaseFirestore.instance
        .collection('login_lookup')
        .doc(contact.evidenceNumber)
        .set({'uid': uid, 'email': email});

    return ProvisionedAccount(serviceNumber: contact.evidenceNumber, tempPassword: password);
  }
}
