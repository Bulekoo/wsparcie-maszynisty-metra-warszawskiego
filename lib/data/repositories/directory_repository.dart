import 'package:cloud_firestore/cloud_firestore.dart';

import '../../models/contact.dart';

class DirectorySnapshot {
  final List<Contact> contacts;
  final DateTime? updatedAt;
  final String? sourceFileName;

  DirectorySnapshot({required this.contacts, this.updatedAt, this.sourceFileName});
}

class DirectoryRepository {
  // Leniwy dostęp zamiast pola — patrz ShiftRepository: DirectoryProvider
  // tworzy to repozytorium w inicjalizatorze pola, a sam powstaje przy
  // starcie aplikacji, więc pole wiązałoby jego utworzenie z gotowością
  // Firebase.
  FirebaseFirestore get _firestore => FirebaseFirestore.instance;
  DocumentReference<Map<String, dynamic>> get _doc =>
      _firestore.collection('directory').doc('contacts');

  Future<DirectorySnapshot> getContacts() async {
    final snapshot = await _doc.get();
    final data = snapshot.data();
    if (data == null) return DirectorySnapshot(contacts: []);
    final rawContacts = (data['contacts'] as List<dynamic>? ?? [])
        .map((m) => Contact.fromMap(m as Map<String, dynamic>))
        .toList();
    final updatedAt = (data['updatedAt'] as Timestamp?)?.toDate();
    return DirectorySnapshot(
      contacts: rawContacts,
      updatedAt: updatedAt,
      sourceFileName: data['sourceFileName'] as String?,
    );
  }

  Future<void> replaceContacts(
    List<Contact> contacts, {
    required String updatedByUid,
    required String sourceFileName,
  }) async {
    await _doc.set({
      'contacts': contacts.map((c) => c.toMap()).toList(),
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedBy': updatedByUid,
      'sourceFileName': sourceFileName,
    });
  }

  /// Dokłada pojedynczy kontakt ręcznie dodany w panelu administratora, bez
  /// nadpisywania całego spisu wgranego z pliku (patrz [replaceContacts]).
  /// `sourceFileName` zostaje nietknięte — to tylko metadana ostatniego
  /// wgranego pliku, nie dotyczy ręcznych dopisków.
  Future<void> addContact(Contact contact, {required String updatedByUid}) async {
    await _doc.set({
      'contacts': FieldValue.arrayUnion([contact.toMap()]),
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedBy': updatedByUid,
    }, SetOptions(merge: true));
  }

  /// Podmienia jeden istniejący kontakt (znaleziony po numerze ewidencyjnym
  /// SPRZED edycji, na wypadek gdyby sam numer też się zmieniał) — czyta
  /// cały spis, podmienia jeden wpis, zapisuje z powrotem. Firestore nie ma
  /// tu dokumentów per-kontakt (cały spis to jedna tablica), więc nie da się
  /// tego zrobić punktowo jak przy [addContact].
  Future<void> updateContact({
    required Contact original,
    required Contact updated,
    required String updatedByUid,
  }) async {
    final snapshot = await getContacts();
    final contacts = snapshot.contacts
        .map((c) => c.evidenceNumber == original.evidenceNumber ? updated : c)
        .toList();
    await _doc.set({
      'contacts': contacts.map((c) => c.toMap()).toList(),
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedBy': updatedByUid,
    }, SetOptions(merge: true));
  }
}
