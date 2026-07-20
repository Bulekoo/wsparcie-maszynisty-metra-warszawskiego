import 'package:cloud_firestore/cloud_firestore.dart';

class RosterPage {
  final String fileName;
  final String contentType;
  final String storagePath;
  final String downloadUrl;

  RosterPage({
    required this.fileName,
    required this.contentType,
    required this.storagePath,
    required this.downloadUrl,
  });

  bool get isImage => contentType.startsWith('image/');

  Map<String, dynamic> toMap() => {
        'fileName': fileName,
        'contentType': contentType,
        'storagePath': storagePath,
        'downloadUrl': downloadUrl,
      };

  factory RosterPage.fromMap(Map<String, dynamic> map) => RosterPage(
        fileName: map['fileName'] as String? ?? '',
        contentType: map['contentType'] as String? ?? 'application/octet-stream',
        storagePath: map['storagePath'] as String? ?? '',
        downloadUrl: map['downloadUrl'] as String? ?? '',
      );
}

class RosterEntry {
  final String id;
  final String label;
  final String line;
  final List<RosterPage> pages;
  final DateTime uploadedAt;
  final String uploadedByUid;

  RosterEntry({
    required this.id,
    required this.label,
    required this.line,
    required this.pages,
    required this.uploadedAt,
    required this.uploadedByUid,
  });

  factory RosterEntry.fromMap(String id, Map<String, dynamic> map) => RosterEntry(
        id: id,
        label: map['label'] as String? ?? '',
        line: map['line'] as String? ?? '',
        pages: ((map['pages'] as List<dynamic>?) ?? [])
            .map((p) => RosterPage.fromMap(p as Map<String, dynamic>))
            .toList(),
        uploadedAt: (map['uploadedAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
        uploadedByUid: map['uploadedByUid'] as String? ?? '',
      );
}
