import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/user_role.dart';
import 'auth_service.dart';

/// Operacje dostępne wyłącznie dla administratora: przegląd i edycja
/// kont innych użytkowników. Firestore Rules egzekwują to niezależnie
/// (patrz firestore.rules) — to tylko warstwa dostępu po stronie klienta.
class AdminService {
  AdminService({FirebaseFirestore? firestore}) : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  Future<List<AppUser>> listUsers() async {
    final snapshot = await _firestore.collection('users').get();
    return snapshot.docs.map((doc) => _fromDoc(doc.id, doc.data())).toList()
      ..sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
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
  }) async {
    await _firestore.collection('users').doc(uid).update({
      'role': role.code,
      'firstName': firstName,
      'lastName': lastName,
      'serviceNumber': serviceNumber,
      'licenseNumber': licenseNumber,
      'phoneNumber': phoneNumber,
      'approved': approved,
    });
  }

  Future<void> approveUser(String uid) async {
    await _firestore.collection('users').doc(uid).update({'approved': true});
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
      );
}
