import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/auth_provider.dart';
import '../providers/roster_provider.dart';

const _monthNames = [
  'stycznia',
  'lutego',
  'marca',
  'kwietnia',
  'maja',
  'czerwca',
  'lipca',
  'sierpnia',
  'września',
  'października',
  'listopada',
  'grudnia',
];

String _suggestedLabel() {
  final now = DateTime.now();
  return 'Grafik ${_monthNames[now.month - 1]} ${now.year}';
}

const _contentTypesByExtension = {
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
};

class RosterUploadScreen extends StatefulWidget {
  const RosterUploadScreen({super.key});

  @override
  State<RosterUploadScreen> createState() => _RosterUploadScreenState();
}

class _RosterUploadScreenState extends State<RosterUploadScreen> {
  late final TextEditingController _labelController;
  Uint8List? _bytes;
  String? _fileName;
  String? _contentType;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _labelController = TextEditingController(text: _suggestedLabel());
  }

  @override
  void dispose() {
    _labelController.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png', 'xlsx'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;

    final file = result.files.first;
    final bytes = file.bytes;
    final extension = file.extension?.toLowerCase();
    if (bytes == null || extension == null || !_contentTypesByExtension.containsKey(extension)) {
      return;
    }
    setState(() {
      _bytes = bytes;
      _fileName = file.name;
      _contentType = _contentTypesByExtension[extension];
    });
  }

  Future<void> _save() async {
    final bytes = _bytes;
    final fileName = _fileName;
    final contentType = _contentType;
    if (bytes == null || fileName == null || contentType == null) return;
    if (_labelController.text.trim().isEmpty) return;

    final auth = context.read<AuthProvider>();
    final roster = context.read<RosterProvider>();

    setState(() => _isSaving = true);
    final success = await roster.addRoster(
      bytes: bytes,
      fileName: fileName,
      contentType: contentType,
      label: _labelController.text.trim(),
      uploadedByUid: auth.appUser!.uid,
    );
    setState(() => _isSaving = false);

    if (success && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Grafik dodany')),
      );
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final roster = context.watch<RosterProvider>();
    final bytes = _bytes;
    final isImage = _contentType?.startsWith('image/') ?? false;

    return Scaffold(
      appBar: AppBar(title: const Text('Dodaj grafik')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('Wybierz zdjęcie grafiku (.jpg, .png) lub plik .xlsx.'),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _pickFile,
            icon: const Icon(Icons.folder_open),
            label: Text(_fileName == null ? 'Wybierz plik' : 'Zmień plik'),
          ),
          if (_fileName != null) ...[
            const SizedBox(height: 8),
            Text('Wybrano: $_fileName', style: const TextStyle(fontWeight: FontWeight.w600)),
          ],
          if (bytes != null && isImage) ...[
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Image.memory(bytes, height: 240, fit: BoxFit.contain),
            ),
          ],
          const SizedBox(height: 16),
          TextField(
            controller: _labelController,
            decoration: const InputDecoration(
              labelText: 'Opis / nazwa grafiku',
              hintText: 'np. Grafik sierpień 2026',
            ),
          ),
          if (roster.errorMessage != null) ...[
            const SizedBox(height: 16),
            Text(roster.errorMessage!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: (bytes == null || _isSaving) ? null : _save,
            icon: const Icon(Icons.cloud_upload),
            label: Text(_isSaving ? 'Wgrywanie...' : 'Dodaj grafik'),
          ),
        ],
      ),
    );
  }
}
