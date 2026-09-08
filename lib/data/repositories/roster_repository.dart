import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';

import '../../models/roster_entry.dart';

class PickedRosterFile {
  final Uint8List bytes;
  final String fileName;
  final String contentType;

  PickedRosterFile({required this.bytes, required this.fileName, required this.contentType});
}

class RosterRepository {
  // Leniwy dostęp zamiast pól — patrz ShiftRepository: RosterProvider tworzy
  // to repozytorium w inicjalizatorze pola, a sam powstaje przy starcie
  // aplikacji.
  FirebaseFirestore get _firestore => FirebaseFirestore.instance;
  FirebaseStorage get _storage => FirebaseStorage.instance;

  CollectionReference<Map<String, dynamic>> get _collection =>
      _firestore.collection('rosters');

  Future<List<RosterEntry>> getRosters() async {
    final snapshot = await _collection.orderBy('uploadedAt', descending: true).get();
    return snapshot.docs.map((doc) => RosterEntry.fromMap(doc.id, doc.data())).toList();
  }

  Future<void> addRoster({
    required String label,
    required String line,
    required List<PickedRosterFile> files,
    required String uploadedByUid,
  }) async {
    final docRef = _collection.doc();
    final pages = <RosterPage>[];

    try {
      for (var i = 0; i < files.length; i++) {
        final file = files[i];
        final storagePath = 'rosters/${docRef.id}/${i}_${file.fileName}';
        final ref = _storage.ref(storagePath);
        await ref.putData(file.bytes, SettableMetadata(contentType: file.contentType));
        final downloadUrl = await ref.getDownloadURL();
        pages.add(RosterPage(
          fileName: file.fileName,
          contentType: file.contentType,
          storagePath: storagePath,
          downloadUrl: downloadUrl,
        ));
      }
    } catch (_) {
      // Jeśli wgrywanie przerwie się w połowie (np. utrata zasięgu pod
      // ziemią), sprzątamy pliki zdążone wgrać w TEJ próbie — inaczej
      // zostałyby osierocone w Storage, bo dokument z odwołaniem do nich
      // nigdy nie powstanie, a instruktor zwykle po prostu spróbuje wgrać
      // ponownie od zera.
      for (final page in pages) {
        try {
          await _storage.ref(page.storagePath).delete();
        } on FirebaseException {
          // najlepszy wysiłek — nie maskujemy oryginalnego błędu
        }
      }
      rethrow;
    }

    await docRef.set({
      'label': label,
      'line': line,
      'pages': pages.map((p) => p.toMap()).toList(),
      'uploadedAt': FieldValue.serverTimestamp(),
      'uploadedByUid': uploadedByUid,
    });
  }

  Future<void> deleteRoster(RosterEntry entry) async {
    await _collection.doc(entry.id).delete();
    for (final page in entry.pages) {
      try {
        await _storage.ref(page.storagePath).delete();
      } on FirebaseException {
        // Plik mógł już zostać usunięty ręcznie — dokument i tak ma zniknąć z listy.
      }
    }
  }
}
