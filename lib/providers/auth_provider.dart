import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart' show User;
import 'package:flutter/foundation.dart';

import '../services/auth_service.dart';
import '../utils/service_number_login.dart';

/// [error]: Firebase pamięta sesję, ale profilu `users/{uid}` nie dało się
/// wczytać (np. web bez cache offline w tunelu, brak uprawnień). Bez tego
/// stanu wyjątek ginął w subskrypcji strumienia, status zostawał [loading]
/// i AuthGate kręcił spinnerem bez końca — bez przycisku „Ponów” ani
/// „Wyloguj”.
enum AuthStatus { loading, signedOut, signedIn, error }

class AuthProvider extends ChangeNotifier {
  final AuthService _authService;
  StreamSubscription? _authSub;

  AuthStatus status = AuthStatus.loading;
  AppUser? appUser;
  String? errorMessage;
  bool isSubmitting = false;

  AuthProvider({AuthService? authService}) : _authService = authService ?? AuthService() {
    _authSub = _authService.authStateChanges.listen(_handleAuthUser);
  }

  Future<void> _handleAuthUser(User? user) async {
    if (user == null) {
      appUser = null;
      status = AuthStatus.signedOut;
      notifyListeners();
      return;
    }
    final AppUser? loaded;
    try {
      loaded = await _authService.loadCurrentAppUser();
    } catch (e) {
      // Nie wylogowujemy: sesja jest dobra, zawiódł tylko odczyt profilu —
      // po odzyskaniu sieci wystarczy „Ponów” (patrz retryLoad).
      errorMessage = 'Nie udało się wczytać danych konta — sprawdź połączenie i spróbuj ponownie.';
      status = AuthStatus.error;
      notifyListeners();
      return;
    }
    if (loaded == null || !loaded.exists) {
      // Profil usunięty przez administratora — nie ma już czego pokazać,
      // więc od razu wylogowujemy zamiast wpuszczać do aplikacji z pustym
      // kontem (patrz komentarz przy AppUser.exists).
      errorMessage = 'To konto zostało usunięte przez administratora.';
      await _authService.signOut();
      appUser = null;
      status = AuthStatus.signedOut;
      notifyListeners();
      return;
    }
    appUser = loaded;
    status = AuthStatus.signedIn;
    notifyListeners();
  }

  /// Ponawia wczytanie profilu po [AuthStatus.error] — strumień
  /// authStateChanges nie wyemituje użytkownika drugi raz sam z siebie.
  Future<void> retryLoad() {
    errorMessage = null;
    status = AuthStatus.loading;
    notifyListeners();
    return _handleAuthUser(_authService.currentUser);
  }

  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }

  Future<bool> signIn(String email, String password) => _submit(() => _authService.signIn(email, password));

  /// Logowanie numerem służbowym może mieć kilka adresów do sprawdzenia
  /// (patrz loginCandidatesFromLookup) — bierzemy pierwszy, który przyjmie
  /// hasło.
  Future<bool> signInWithAny(List<String> identifiers, String password) => _submit(
        () => signInFirstMatching(identifiers, (identifier) => _authService.signIn(identifier, password)),
      );

  Future<bool> updateProfile({
    required String phoneNumber,
    required String secondaryPhone,
    required String homeStationLine,
    required String homeStationCode,
  }) {
    final uid = appUser!.uid;
    return _submit(() => _authService.updateProfile(
          uid,
          phoneNumber: phoneNumber,
          secondaryPhone: secondaryPhone,
          homeStationLine: homeStationLine,
          homeStationCode: homeStationCode,
        ));
  }

  Future<bool> _submit(Future<AppUser> Function() action) async {
    isSubmitting = true;
    errorMessage = null;
    notifyListeners();
    try {
      appUser = await action();
      isSubmitting = false;
      notifyListeners();
      return true;
    } catch (e) {
      errorMessage = _friendlyError(e);
      isSubmitting = false;
      notifyListeners();
      return false;
    }
  }

  Future<void> signOut() => _authService.signOut();

  Future<bool> sendPasswordResetEmail(String email) async {
    isSubmitting = true;
    errorMessage = null;
    notifyListeners();
    try {
      await _authService.sendPasswordResetEmail(email);
      isSubmitting = false;
      notifyListeners();
      return true;
    } catch (e) {
      errorMessage = _friendlyError(e);
      isSubmitting = false;
      notifyListeners();
      return false;
    }
  }

  Future<bool> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    isSubmitting = true;
    errorMessage = null;
    notifyListeners();
    try {
      await _authService.changePassword(
        currentPassword: currentPassword,
        newPassword: newPassword,
      );
      appUser = await _authService.loadCurrentAppUser();
      isSubmitting = false;
      notifyListeners();
      return true;
    } catch (e) {
      final message = e.toString();
      errorMessage = (message.contains('invalid-credential') || message.contains('wrong-password'))
          ? 'Nieprawidłowe obecne hasło'
          : _friendlyError(e);
      isSubmitting = false;
      notifyListeners();
      return false;
    }
  }

  Future<bool> addRecoveryEmail(String newEmail) =>
      _submit(() => _authService.addRecoveryEmail(newEmail));

  /// Ponownie wczytuje dane konta z Firestore (np. by sprawdzić, czy
  /// administrator już zatwierdził dostęp). Zwraca true, jeśli konto jest
  /// już zatwierdzone.
  Future<bool> refreshAppUser() async {
    final refreshed = await _authService.loadCurrentAppUser();
    if (refreshed != null) {
      appUser = refreshed;
      notifyListeners();
    }
    return refreshed?.approved ?? false;
  }

  String _friendlyError(Object e) {
    final message = e.toString();
    if (message.contains('invalid-credential') || message.contains('wrong-password')) {
      return 'Nieprawidłowy e-mail lub hasło';
    }
    if (message.contains('email-already-in-use')) {
      return 'Ten adres e-mail jest już zarejestrowany';
    }
    if (message.contains('weak-password')) {
      return 'Hasło jest zbyt słabe (min. 6 znaków)';
    }
    if (message.contains('user-not-found')) {
      return 'Nie znaleziono konta z tym adresem e-mail';
    }
    if (message.contains('invalid-email')) {
      return 'Nieprawidłowy adres e-mail';
    }
    return 'Wystąpił błąd. Spróbuj ponownie.';
  }
}
