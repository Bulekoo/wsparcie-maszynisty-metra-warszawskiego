import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';

import '../../models/roster_entry.dart';

class RosterRepository {
  final _firestore = FirebaseFirestore.instance;
  final _storage = FirebaseStorage.instance;

  CollectionReference<Map<String, dynamic>> get _collection =>
      _firestore.collection('rosters');

  Future<List<RosterEntry>> getRosters() async {
    final snapshot = await _collection.orderBy('uploadedAt', descending: true).get();
    return snapshot.docs.map((doc) => RosterEntry.fromMap(doc.id, doc.data())).toList();
  }

  Future<void> addRoster({
    required Uint8List bytes,
    required String fileName,
    required String contentType,
    required String label,
    required String uploadedByUid,
  }) async {
    final docRef = _collection.doc();
    final storagePath = 'rosters/${docRef.id}_$fileName';
    final ref = _storage.ref(storagePath);
    await ref.putData(bytes, SettableMetadata(contentType: contentType));
    final downloadUrl = await ref.getDownloadURL();

    await docRef.set({
      'label': label,
      'fileName': fileName,
      'contentType': contentType,
      'storagePath': storagePath,
      'downloadUrl': downloadUrl,
      'uploadedAt': FieldValue.serverTimestamp(),
      'uploadedByUid': uploadedByUid,
    });
  }

  Future<void> deleteRoster(RosterEntry entry) async {
    await _collection.doc(entry.id).delete();
    try {
      await _storage.ref(entry.storagePath).delete();
    } on FirebaseException {
      // Plik mógł już zostać usunięty ręcznie — dokument i tak ma zniknąć z listy.
    }
  }
}
