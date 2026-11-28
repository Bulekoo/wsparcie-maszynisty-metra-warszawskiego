import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';

import '../models/capability.dart';
import '../models/machinist_authorization.dart';
import '../models/staff_position.dart';
import '../models/user_role.dart';
import '../utils/service_number_login.dart';
import 'auth_service.dart';

/// Nowy numer służbowy ma już wpis w `login_lookup` należący do INNEGO
/// konta — zapis przepiąłby logowanie tym numerem na cudze konto, więc
/// odmawiamy zamiast nadpisywać.
class ServiceNumberTakenException implements Exception {
  final String serviceNumber;

  ServiceNumberTakenException(this.serviceNumber);

  @override
  String toString() =>
      'Numer służbowy $serviceNumber jest już przypisany do innego konta';
}

/// Operacje dostępne wyłącznie dla administratora aplikacji: przegląd i
/// edycja kont innych użytkowników. Firestore Rules egzekwują to niezależnie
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

  /// [access] to całość tego, kim ktoś jest i co mu wolno (stanowisko,
  /// flaga administratora, uprawnienia nadane indywidualnie). Zapisujemy
  /// komplet pól z [UserAccess.toUserData] — nowe (`position`, `isAdmin`,
  /// `extraCapabilities`) razem z dawnymi (`role`, `canUseBreakPlanner`,
  /// `isBetaTester`) — w jednym zapisie, żeby starsze wersje aplikacji na
  /// telefonach i reguły sprzed stanowisk nigdy nie zobaczyły konta, w
  /// którym nowe i dawne pola mówią co innego.
  Future<void> updateUser(
    String uid, {
    required UserAccess access,
    required String firstName,
    required String lastName,
    required String serviceNumber,
    required String licenseNumber,
    required String phoneNumber,
    required bool approved,
  }) async {
    final userRef = _firestore.collection('users').doc(uid);
    // Stary numer bierzemy z bazy, nie z ekranu — to on wskazuje, który wpis
    // `login_lookup` należy przenieść.
    final current = await userRef.get();
    final currentData = current.data() ?? const <String, dynamic>{};
    final oldServiceNumber =
        (currentData['serviceNumber'] as String? ?? '').trim();

    final batch = _firestore.batch();
    batch.update(userRef, {
      ...access.toUserData(),
      'firstName': firstName,
      'lastName': lastName,
      'serviceNumber': serviceNumber,
      'licenseNumber': licenseNumber,
      'phoneNumber': phoneNumber,
      'approved': approved,
    });
    if (serviceNumber.trim() != oldServiceNumber) {
      await _moveLoginLookup(
        batch,
        uid: uid,
        from: oldServiceNumber,
        to: serviceNumber.trim(),
        accountEmail: currentData['email'] as String? ?? '',
      );
    }
    await batch.commit();
  }

  /// Konto założone z listy kontaktów loguje się numerem służbowym przez
  /// wpis `login_lookup/{numer}` (patrz resolveLoginIdentifiers). Sama
  /// zmiana pola `serviceNumber` w profilu zostawiała ten wpis pod starym
  /// numerem: nowym numerem nie dało się zalogować, stary logował dalej
  /// przez osierocony wpis, a deleteUser (kasujący po nowym numerze) nigdy
  /// go nie sprzątał. Dlatego wpis wędruje razem z numerem, w tym samym
  /// batchu co profil.
  Future<void> _moveLoginLookup(
    WriteBatch batch, {
    required String uid,
    required String from,
    required String to,
    required String accountEmail,
  }) async {
    final lookups = _firestore.collection('login_lookup');

    Map<String, dynamic>? oldEntry;
    if (from.isNotEmpty) {
      final oldDoc = await lookups.doc(from).get();
      // Wpis innego konta pod starym numerem (np. numer odzyskany po kimś)
      // nie jest nasz — nie ruszamy go.
      if (oldDoc.exists && oldDoc.data()?['uid'] == uid) {
        oldEntry = oldDoc.data();
        batch.delete(oldDoc.reference);
      }
    }

    if (to.isEmpty) return;
    final newDoc = await lookups.doc(to).get();
    if (newDoc.exists && newDoc.data()?['uid'] != uid) {
      throw ServiceNumberTakenException(to);
    }
    // E-mail logowania: ze starego wpisu (może już być prawdziwy adres po
    // potwierdzeniu, patrz AuthService._loadAppUser), a gdy wpisu nie było
    // — pseudo-adres z profilu, o ile konto w ogóle loguje się numerem.
    final loginEmail = oldEntry?['email'] as String? ??
        (accountEmail.endsWith('@$pseudoEmailDomain') ? accountEmail : null);
    if (loginEmail == null || loginEmail.isEmpty) return;
    batch.set(newDoc.reference, {
      ...?oldEntry,
      'uid': uid,
      'email': loginEmail,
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

  AppUser _fromDoc(String uid, Map<String, dynamic> data) {
    final access = UserAccess.fromUserData(data);
    return AppUser(
      uid: uid,
      email: data['email'] as String? ?? '',
      // Konstruktor AppUser wciąż wymaga dawnej roli (zniknie przy sprzątaniu
      // po przepięciu wszystkich ekranów). Wyliczamy ją z [access], a nie
      // czytamy surowego pola `role`, żeby ekrany jeszcze pytające o rolę
      // widziały to samo, co mówi stanowisko i flaga administratora — także
      // dla dokumentu, w którym ktoś ustawił same nowe pola.
      role: UserRoleCode.fromCode(
        legacyRoleCodeFor(position: access.position, isAdmin: access.isAdmin),
      ),
      firstName: data['firstName'] as String? ?? '',
      lastName: data['lastName'] as String? ?? '',
      serviceNumber: data['serviceNumber'] as String? ?? '',
      licenseNumber: data['licenseNumber'] as String? ?? '',
      phoneNumber: data['phoneNumber'] as String? ?? '',
      approved: data['approved'] as bool? ?? true,
      authorizations: MachinistAuthorization.listFromDynamic(
        data['authorizations'],
      ),
      access: access,
    );
  }
}
