import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import '../models/capability.dart';
import '../models/machinist_authorization.dart';
import '../models/staff_position.dart';
import '../models/user_role.dart';
import '../utils/service_number_login.dart';

class AppUser {
  final String uid;
  final String email;
  final UserRole role;
  final String firstName;
  final String lastName;
  final String serviceNumber;
  final String licenseNumber;
  final String phoneNumber;
  final String secondaryPhone;
  final String homeStationLine;
  final String homeStationCode;
  final bool approved;
  final bool mustChangePassword;
  final String recoveryEmail;

  /// Adnotacja ze spisu telefonów, gdy [licenseNumber] jest puste bo osoba
  /// nie ma jeszcze numeru maszynisty (np. "kursant od 11.05.2026") — numer
  /// nadawany jest dopiero po zdaniu egzaminów. Ustawiane przy zakładaniu
  /// konta, edytowalne tylko przez administratora.
  final String licenseStatus;

  /// False, gdy dokument `users/{uid}` już nie istnieje — administrator
  /// usunął konto. Firebase Auth nie pozwala klientowi skasować cudzego
  /// konta bez jego hasła, więc "usunięcie" konta w tej aplikacji polega na
  /// wykasowaniu profilu i zablokowaniu dostępu (patrz AuthProvider) —
  /// samo konto logowania w Firebase Auth technicznie zostaje, ale nie da
  /// się nim już nigdzie zalogować.
  final bool exists;

  /// Autoryzacje (linie/stacja/seria taboru) — edytowalne przez
  /// administratora lub instruktora, patrz AuthorizationEditScreen.
  final List<MachinistAuthorization> authorizations;

  /// Ustawiane wyłącznie przez administratora (AdminUserEditScreen) — daje
  /// dostęp do funkcji eksperymentalnych (np. auto-wykrywanie odjazdu na
  /// Zegarze punktualności) bez konieczności nadawania roli administratora.
  final bool isBetaTester;

  /// Ustawiane wyłącznie przez administratora (AdminUserEditScreen) — daje
  /// dostęp do "Generator przerw" pojedynczej osobie bez nadawania roli
  /// instruktora/administratora (ci mają dostęp zawsze, patrz home_screen.dart).
  final bool canUseBreakPlanner;

  /// Stanowisko + uprawnienia (patrz capability.dart). Ekrany pytają o
  /// [can], nie o [role] — dawna rola zostaje tylko do czasu przepięcia
  /// ostatnich miejsc i dla zgodności ze starszymi dokumentami.
  late final UserAccess access;

  StaffPosition get position => access.position;
  bool get isAdmin => access.isAdmin;
  bool can(Capability capability) => access.can(capability);

  AppUser({
    required this.uid,
    required this.email,
    required this.role,
    this.firstName = '',
    this.lastName = '',
    this.serviceNumber = '',
    this.licenseNumber = '',
    this.phoneNumber = '',
    this.secondaryPhone = '',
    this.homeStationLine = '',
    this.homeStationCode = '',
    this.approved = true,
    this.mustChangePassword = false,
    this.recoveryEmail = '',
    this.licenseStatus = '',
    this.exists = true,
    this.authorizations = const [],
    this.isBetaTester = false,
    this.canUseBreakPlanner = false,
    UserAccess? access,
  }) {
    // Bez jawnego [access] (testy, miejsca sprzed stanowisk) wyliczamy go z
    // dawnej roli i dawnych przełączników — tak samo, jak czyta się stary
    // dokument z Firestore.
    this.access = access ??
        UserAccess.fromUserData({
          'role': role.code,
          'canUseBreakPlanner': canUseBreakPlanner,
          'isBetaTester': isBetaTester,
        });
  }

  bool get hasProfileData => firstName.isNotEmpty || lastName.isNotEmpty;

  String get displayName => hasProfileData ? '$firstName $lastName'.trim() : email;

  /// Konto założone przez administratora z listy kontaktów loguje się
  /// numerem służbowym, a Firebase Auth ma pod spodem pseudo-e-mail w tej
  /// domenie — dopóki właściciel nie doda i nie potwierdzi prawdziwego maila,
  /// przypomnienie hasła nie zadziała (patrz AddRecoveryEmailScreen).
  bool get hasProvisionedLogin => email.endsWith('@$pseudoEmailDomain');
}

/// Warstwa nad Firebase Auth + Firestore. Samodzielna rejestracja jest
/// wyłączona — jedyny sposób założenia konta to AccountProvisioningService
/// (Panel administratora), więc tu zostało tylko logowanie i zarządzanie
/// istniejącym kontem. Rola użytkownika trzymana jest w dokumencie
/// `users/{uid}` (pole `role`); zmienia ją administrator w panelu.
///
/// Konta istniejące sprzed wprowadzenia flagi `approved` (bez tego pola w
/// dokumencie) są traktowane jako już zatwierdzone.
class AuthService {
  AuthService({FirebaseAuth? auth, FirebaseFirestore? firestore})
      : _auth = auth ?? FirebaseAuth.instance,
        _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseAuth _auth;
  final FirebaseFirestore _firestore;

  Stream<User?> get authStateChanges => _auth.authStateChanges();

  User? get currentUser => _auth.currentUser;

  Future<AppUser> signIn(String email, String password) async {
    final credential = await _auth.signInWithEmailAndPassword(email: email, password: password);
    return _loadAppUser(credential.user!);
  }

  Future<void> signOut() => _auth.signOut();

  Future<void> sendPasswordResetEmail(String email) =>
      _auth.sendPasswordResetEmail(email: email);

  /// Zmiana hasła wymaga ponownego uwierzytelnienia obecnym hasłem — Firebase
  /// odrzuca `updatePassword` samym tokenem sesji, jeśli logowanie nie było
  /// "świeże" (`requires-recent-login`).
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final user = _auth.currentUser!;
    final credential = EmailAuthProvider.credential(
      email: user.email!,
      password: currentPassword,
    );
    await user.reauthenticateWithCredential(credential);
    await user.updatePassword(newPassword);
    // Konta zakładane przez administratora z hasłem tymczasowym mają tę flagę
    // ustawioną na true — po udanej zmianie hasła już nie blokujemy dostępu.
    await _firestore.collection('users').doc(user.uid).update({'mustChangePassword': false});
  }

  Future<AppUser?> loadCurrentAppUser() async {
    final user = _auth.currentUser;
    if (user == null) return null;
    return _loadAppUser(user);
  }

  /// Wysyła link weryfikacyjny na prawdziwy adres e-mail i zapisuje go w
  /// profilu — od tego momentu login numerem służbowym nadal działa
  /// (Firebase nie zmienia faktycznego e-maila konta, dopóki użytkownik nie
  /// kliknie linku), ale wpis w profilu daje znać, że e-mail do
  /// przypomnienia hasła już czeka na potwierdzenie.
  Future<AppUser> addRecoveryEmail(String newEmail) async {
    final user = _auth.currentUser!;
    await user.verifyBeforeUpdateEmail(newEmail);
    await _firestore.collection('users').doc(user.uid).update({'recoveryEmail': newEmail});
    final appUser = await _loadAppUser(user);
    // Od razu dopisujemy adres jako `pendingEmail` do mapowania numeru
    // służbowego — po kliknięciu linku Firebase wylogowuje wszystkie
    // sesje, więc ekran logowania musi znać nowy adres ZANIM ktokolwiek
    // zdąży się zalogować i naprawić wpis (patrz loginCandidatesFromLookup).
    // Jesteśmy online (verifyBeforeUpdateEmail właśnie się udało), więc
    // czekamy na zapis; błąd nie cofa już wysłanego linku, tylko go
    // odnotowujemy — awaryjnie wpis naprawi _loadAppUser po logowaniu.
    if (appUser.serviceNumber.isNotEmpty) {
      try {
        await _firestore
            .collection('login_lookup')
            .doc(appUser.serviceNumber)
            .set({'uid': user.uid, 'pendingEmail': newEmail}, SetOptions(merge: true));
      } catch (e) {
        debugPrint('login_lookup/${appUser.serviceNumber}: nie zapisano pendingEmail: $e');
      }
    }
    return appUser;
  }

  /// Dane tożsamości (imię, nazwisko, numer służbowy, numer maszynisty)
  /// pochodzą ze spisu telefonów i ustawia je wyłącznie administrator przy
  /// zakładaniu konta lub w panelu — maszynista może zmienić tylko swój
  /// numer telefonu, dodatkowy numer kontaktowy i stację macierzystą.
  Future<AppUser> updateProfile(
    String uid, {
    required String phoneNumber,
    required String secondaryPhone,
    required String homeStationLine,
    required String homeStationCode,
  }) async {
    await _firestore.collection('users').doc(uid).update({
      'phoneNumber': phoneNumber,
      'secondaryPhone': secondaryPhone,
      'homeStationLine': homeStationLine,
      'homeStationCode': homeStationCode,
    });
    return _loadAppUser(_auth.currentUser!);
  }

  Future<AppUser> _loadAppUser(User user) async {
    // Offline (np. pod ziemią) reload po prostu się nie uda — zostajemy przy
    // ostatnio znanym, lokalnie zapamiętanym stanie konta, zamiast wywalać
    // cały ekran logowania na braku sieci.
    try {
      await user.reload();
    } catch (_) {
      // ignorujemy — patrz komentarz wyżej
    }
    final refreshedUser = _auth.currentUser ?? user;

    final doc = await _firestore.collection('users').doc(refreshedUser.uid).get();
    if (!doc.exists) {
      return AppUser(uid: refreshedUser.uid, email: refreshedUser.email ?? '', role: UserRole.maszynista, exists: false);
    }
    final data = doc.data() ?? {};
    final role = UserRoleCode.fromCode(data['role'] as String?);
    final serviceNumber = data['serviceNumber'] as String? ?? '';
    final recoveryEmail = data['recoveryEmail'] as String? ?? '';

    // Użytkownik kliknął link weryfikacyjny wysłany przez addRecoveryEmail —
    // Firebase już zmienił faktyczny e-mail konta. Zaktualizuj mapowanie
    // numeru służbowego, żeby kolejne logowanie trafiało pod nowy adres
    // od razu, bez próbowania `pendingEmail` (patrz loginCandidatesFromLookup).
    // Celowo bez await: na natywnych platformach zapis bez sieci (pod
    // ziemią) czeka na potwierdzenie serwera i zablokowałby start aplikacji;
    // błąd tylko odnotowujemy — logowanie i tak działa przez pendingEmail.
    if (recoveryEmail.isNotEmpty &&
        refreshedUser.email == recoveryEmail &&
        serviceNumber.isNotEmpty) {
      unawaited(
        _firestore.collection('login_lookup').doc(serviceNumber).set(
          {
            'uid': refreshedUser.uid,
            'email': recoveryEmail,
            'pendingEmail': FieldValue.delete(),
          },
          SetOptions(merge: true),
        ).catchError((Object e) {
          debugPrint('login_lookup/$serviceNumber: nie zaktualizowano e-maila: $e');
        }),
      );
    }

    return AppUser(
      uid: refreshedUser.uid,
      email: refreshedUser.email ?? '',
      role: role,
      firstName: data['firstName'] as String? ?? '',
      lastName: data['lastName'] as String? ?? '',
      serviceNumber: serviceNumber,
      licenseNumber: data['licenseNumber'] as String? ?? '',
      phoneNumber: data['phoneNumber'] as String? ?? '',
      secondaryPhone: data['secondaryPhone'] as String? ?? '',
      homeStationLine: data['homeStationLine'] as String? ?? '',
      homeStationCode: data['homeStationCode'] as String? ?? '',
      approved: data['approved'] as bool? ?? true,
      mustChangePassword: data['mustChangePassword'] as bool? ?? false,
      recoveryEmail: recoveryEmail,
      licenseStatus: data['licenseStatus'] as String? ?? '',
      authorizations: MachinistAuthorization.listFromDynamic(data['authorizations']),
      isBetaTester: data['isBetaTester'] as bool? ?? false,
      canUseBreakPlanner: data['canUseBreakPlanner'] as bool? ?? false,
      access: UserAccess.fromUserData(data),
    );
  }
}
