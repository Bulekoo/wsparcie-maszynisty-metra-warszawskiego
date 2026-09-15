import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';

import '../models/machinist_authorization.dart';
import '../models/user_role.dart';
import 'auth_service.dart';

/// Operacje dostępne wyłącznie dla administratora: przegląd i edycja
/// kont innych użytkowników. Firestore Rules egzekwują to niezależnie
/// (patrz firestore.rules) — to tylko warstwa dostępu po stronie klienta.
class AdminService {
  AdminService({FirebaseFirestore? firestore})
    : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  Future<List<AppUser>> listUsers() async {
    final snapshot = await _firestore.collection('users').get();
    return snapshot.docs.map((doc) => _fromDoc(doc.id, doc.data())).toList()
      ..sort(
        (a, b) =>
            a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()),
      );
  }

  Future<void> updateUser(
    String uid, {
    required UserRole role,
    required String firstName,
    required String lastName,
    required String serviceNumber,
    required String licenseNumber,
    required String phoneNumber,
    required bool approved,
    required bool isBetaTester,
    required bool canUseBreakPlanner,
  }) async {
    await _firestore.collection('users').doc(uid).update({
      'role': role.code,
      'firstName': firstName,
      'lastName': lastName,
      'serviceNumber': serviceNumber,
      'licenseNumber': licenseNumber,
      'phoneNumber': phoneNumber,
      'approved': approved,
      'isBetaTester': isBetaTester,
      'canUseBreakPlanner': canUseBreakPlanner,
    });
  }

  Future<void> approveUser(String uid) async {
    await _firestore.collection('users').doc(uid).update({'approved': true});
  }

  /// Osobna metoda (nie część [updateUser]) — reguły Firestore pozwalają
  /// instruktorowi zapisać wyłącznie to pole (patrz firestore.rules), więc
  /// wysyłamy tylko je, bez reszty profilu.
  Future<void> updateAuthorizations(
    String uid,
    List<MachinistAuthorization> authorizations,
  ) async {
    await _firestore.collection('users').doc(uid).update({
      'authorizations': authorizations.map((a) => a.toMap()).toList(),
    });
  }

  /// Jednorazowe przemapowanie autoryzacji wszystkich kont ze starego
  /// schematu (M1/M2/Metropolis/Inspiro/Skoda) na nowy tabor+linia (patrz
  /// MachinistAuthorization, functions/index.js#migrateLegacyAuthorizations)
  /// — działa na serwerze (Admin SDK), bo dotyka `authorizations` cudzych
  /// kont, czego Firestore Rules celowo nie pozwalają robić z klienta.
  /// Bezpieczne do wielokrotnego uruchomienia — po pierwszym udanym
  /// przebiegu kolejne zwracają usersChanged: 0.
  Future<int> migrateLegacyAuthorizations() async {
    final functions = FirebaseFunctions.instanceFor(region: 'europe-west1');
    final callable = functions.httpsCallable('migrateLegacyAuthorizations');
    final response = await callable.call();
    final data = Map<String, dynamic>.from(response.data as Map);
    return (data['usersChanged'] as num?)?.toInt() ?? 0;
  }

  /// Kasuje profil konta (i wpis w `login_lookup`, jeśli logowało się
  /// numerem służbowym) i tym samym trwale blokuje dostęp do aplikacji —
  /// patrz komentarz przy [AppUser.exists] i AuthProvider. Samo konto
  /// logowania w Firebase Auth technicznie zostaje (klient nie może
  /// skasować cudzego konta bez jego hasła), ale nie da się nim już nigdzie
  /// zalogować w aplikacji.
  Future<void> deleteUser(AppUser user) async {
    final batch = _firestore.batch();
    batch.delete(_firestore.collection('users').doc(user.uid));
    if (user.serviceNumber.isNotEmpty) {
      batch.delete(
        _firestore.collection('login_lookup').doc(user.serviceNumber),
      );
    }
    await batch.commit();
  }

  AppUser _fromDoc(String uid, Map<String, dynamic> data) => AppUser(
    uid: uid,
    email: data['email'] as String? ?? '',
    role: UserRoleCode.fromCode(data['role'] as String?),
    firstName: data['firstName'] as String? ?? '',
    lastName: data['lastName'] as String? ?? '',
    serviceNumber: data['serviceNumber'] as String? ?? '',
    licenseNumber: data['licenseNumber'] as String? ?? '',
    phoneNumber: data['phoneNumber'] as String? ?? '',
    approved: data['approved'] as bool? ?? true,
    authorizations: MachinistAuthorization.listFromDynamic(
      data['authorizations'],
    ),
    isBetaTester: data['isBetaTester'] as bool? ?? false,
    canUseBreakPlanner: data['canUseBreakPlanner'] as bool? ?? false,
  );
}
