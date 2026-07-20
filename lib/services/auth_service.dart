import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../models/user_role.dart';

class AppUser {
  final String uid;
  final String email;
  final UserRole role;

  AppUser({required this.uid, required this.email, required this.role});
}

/// Warstwa nad Firebase Auth + Firestore. Rola użytkownika trzymana jest
/// w dokumencie `users/{uid}` (pole `role`); nowi użytkownicy dostają
/// domyślnie rolę "maszynista" — instruktor/administrator nadaje rolę
/// ręcznie (np. edytując dokument w konsoli Firebase) do czasu powstania
/// panelu administracyjnego w aplikacji.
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

  Future<AppUser> register(String email, String password) async {
    final credential = await _auth.createUserWithEmailAndPassword(email: email, password: password);
    final user = credential.user!;
    await _firestore.collection('users').doc(user.uid).set({
      'email': user.email,
      'role': UserRole.maszynista.code,
      'createdAt': FieldValue.serverTimestamp(),
    });
    return AppUser(uid: user.uid, email: user.email ?? email, role: UserRole.maszynista);
  }

  Future<void> signOut() => _auth.signOut();

  Future<AppUser?> loadCurrentAppUser() async {
    final user = _auth.currentUser;
    if (user == null) return null;
    return _loadAppUser(user);
  }

  Future<AppUser> _loadAppUser(User user) async {
    final doc = await _firestore.collection('users').doc(user.uid).get();
    final role = UserRoleCode.fromCode(doc.data()?['role'] as String?);
    return AppUser(uid: user.uid, email: user.email ?? '', role: role);
  }
}
