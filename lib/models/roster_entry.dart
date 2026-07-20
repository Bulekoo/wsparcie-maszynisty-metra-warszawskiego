import 'package:cloud_firestore/cloud_firestore.dart';

class RosterEntry {
  final String id;
  final String label;
  final String fileName;
  final String contentType;
  final String storagePath;
  final String downloadUrl;
  final DateTime uploadedAt;
  final String uploadedByUid;

  RosterEntry({
    required this.id,
    required this.label,
    required this.fileName,
    required this.contentType,
    required this.storagePath,
    required this.downloadUrl,
    required this.uploadedAt,
    required this.uploadedByUid,
  });

  bool get isImage => contentType.startsWith('image/');

  factory RosterEntry.fromMap(String id, Map<String, dynamic> map) => RosterEntry(
        id: id,
        label: map['label'] as String? ?? '',
        fileName: map['fileName'] as String? ?? '',
        contentType: map['contentType'] as String? ?? 'application/octet-stream',
        storagePath: map['storagePath'] as String? ?? '',
        downloadUrl: map['downloadUrl'] as String? ?? '',
        uploadedAt: (map['uploadedAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
        uploadedByUid: map['uploadedByUid'] as String? ?? '',
      );
}
